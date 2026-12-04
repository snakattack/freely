import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:freely/core/ssh/ssh_command_executor.dart';
import 'package:freely/features/servers/data/server_operating_system_parser.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/servers/domain/server_connection_transport.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/domain/server_sudo_password.dart';

typedef ServerSshSocketConnector = Future<SSHSocket> Function(
  String host,
  int port, {
  Duration? timeout,
});

typedef ServerSshClientFactory = SSHClient Function(
  SSHSocket socket, {
  required String username,
  required SSHHostkeyVerifyHandler verifyHostKey,
  required Duration handshakeTimeout,
  required Duration authTimeout,
  SSHPasswordRequestHandler? passwordRequest,
  List<SSHKeyPair>? identities,
});

SSHClient _createClient(
  SSHSocket socket, {
  required String username,
  required SSHHostkeyVerifyHandler verifyHostKey,
  required Duration handshakeTimeout,
  required Duration authTimeout,
  SSHPasswordRequestHandler? passwordRequest,
  List<SSHKeyPair>? identities,
}) => SSHClient(
  socket,
  username: username,
  onVerifyHostKey: verifyHostKey,
  onPasswordRequest: passwordRequest,
  identities: identities,
  handshakeTimeout: handshakeTimeout,
  authTimeout: authTimeout,
);

void _decodePrivateKey((SendPort, String, String?) request) {
  final (port, privateKey, passphrase) = request;
  var encrypted = false;
  try {
    encrypted = SSHKeyPair.isEncryptedPem(privateKey);
    if (encrypted && SSHPem.decode(privateKey).type == 'EC PRIVATE KEY') {
      port.send(ServerConnectionError.unsupportedKey);
      return;
    }
    if (encrypted && passphrase == null) {
      port.send(ServerConnectionError.passphraseRequired);
      return;
    }
    port.send(SSHKeyPair.fromPem(privateKey, passphrase));
  } on Object catch (error) {
    port.send(switch (error) {
      UnsupportedError() => ServerConnectionError.unsupportedKey,
      SSHKeyDecryptError() =>
        encrypted
            ? ServerConnectionError.invalidPassphrase
            : ServerConnectionError.invalidKey,
      _ => ServerConnectionError.invalidKey,
    });
  }
}

class DartSshServerTransport
    implements
        ServerConnectionTransport,
        ServerConnectionSession,
        SshCommandExecutor {
  new({
    ServerSshSocketConnector? socketConnector,
    ServerSshClientFactory? clientFactory,
    this.connectTimeout = const Duration(seconds: 10),
    this.handshakeTimeout = const Duration(seconds: 15),
    this.authTimeout = const Duration(seconds: 15),
    this.operatingSystemTimeout = const Duration(seconds: 5),
    this.rebootTimeout = const Duration(seconds: 8),
    this.decodeTimeout = const Duration(seconds: 15),
    this.closeTimeout = const Duration(seconds: 2),
  }) : _socketConnector = socketConnector ?? SSHSocket.connect,
       _clientFactory = clientFactory ?? _createClient {
    _done.future.ignore();
  }

  final ServerSshSocketConnector _socketConnector;
  final ServerSshClientFactory _clientFactory;
  final Duration connectTimeout;
  final Duration handshakeTimeout;
  final Duration authTimeout;
  final Duration operatingSystemTimeout;
  final Duration rebootTimeout;
  final Duration decodeTimeout;
  final Duration closeTimeout;
  final _cancelled = Completer<void>();
  final _done = Completer<void>();
  SSHSocket? _socket;
  SSHClient? _client;
  SSHSession? _channel;
  Isolate? _worker;
  ReceivePort? _keyPort;
  bool _closed = false;
  bool _authenticated = false;
  bool _operationActive = false;
  bool _rebootStarted = false;
  Future<void>? _closeFuture;

  static const rebootCommand = r'''
LC_ALL=C; export LC_ALL
[ "$(/usr/bin/uname -s)" = Linux ] || exit 70
[ -x /usr/bin/systemctl ] || exit 71
if [ "$(/usr/bin/id -u)" = 0 ]; then
  exec /usr/bin/systemctl --no-ask-password --no-block --no-wall reboot
fi
[ -x /usr/bin/sudo ] || exit 71
exec /usr/bin/sudo -n -- /usr/bin/systemctl --no-ask-password --no-block --no-wall reboot
''';

  static final String passwordRebootCommand = rebootCommand.replaceFirst(
    '/usr/bin/sudo -n --',
    "/usr/bin/sudo -S -p '' --",
  );

  static const operatingSystemCommand = r'''
LC_ALL=C; export LC_ALL
[ "$(/usr/bin/uname -s)" = Linux ] || exit 70
printf 'FREELY_LINUX\n'
if [ -e /etc/os-release ]; then
  /usr/bin/cat /etc/os-release
elif [ -e /usr/lib/os-release ]; then
  /usr/bin/cat /usr/lib/os-release
fi
''';

  @override
  Future<String?> readOperatingSystem() async {
    _ensureOpen();
    if (!_authenticated || _operationActive) {
      return null;
    }
    _operationActive = true;
    SSHSession? channel;
    var expired = false;
    final bytes = BytesBuilder(copy: false);
    var count = 0;
    try {
      return await _bounded(() async {
        channel = await _client!.execute(operatingSystemCommand);
        if (expired || _closed) {
          channel!.close();
          channel = null;
          return null;
        }
        _channel = channel;
        void consume(Uint8List chunk, {required bool retain}) {
          count += chunk.length;
          if (count > 8192) throw const FormatException('Invalid OS data');
          if (retain) {
            bytes.add(chunk);
          }
        }

        await Future.wait<void>([
          channel!.stdout.forEach((chunk) => consume(chunk, retain: true)),
          channel!.stderr.forEach((chunk) => consume(chunk, retain: false)),
          channel!.done,
        ], eagerError: true);
        if (channel!.exitSignal != null || channel!.exitCode == null) {
          return null;
        }
        return const ServerOperatingSystemParser().parse(
          utf8.decode(bytes.toBytes()),
        );
      }(), operatingSystemTimeout);
    } on Object {
      final header = utf8
          .decode(bytes.toBytes(), allowMalformed: true)
          .split('\n')
          .first
          .trim();
      return header == 'FREELY_LINUX' ? 'Linux' : null;
    } finally {
      expired = true;
      _operationActive = false;
      if (identical(_channel, channel)) _channel = null;
      channel?.close();
    }
  }

  @override
  Future<void> get done => _done.future;

  Future<T> _bounded<T>(Future<T> future, Duration timeout) => Future.any<T>([
    future,
    _cancelled.future.then<T>(
      (_) => throw const ServerConnectionException(
        ServerConnectionError.unreachable,
      ),
    ),
  ]).timeout(timeout);

  void _ensureOpen() {
    if (_closed) {
      throw const ServerConnectionException(ServerConnectionError.unreachable);
    }
  }

  Future<SSHSocket> _openSocket(ServerEndpoint endpoint) async {
    _ensureOpen();
    final connecting =
        _socketConnector(
          endpoint.ip,
          endpoint.port,
          timeout: connectTimeout,
        ).then((socket) {
          if (_closed) {
            socket.destroy();
            throw const ServerConnectionException(
              ServerConnectionError.unreachable,
            );
          }
          _socket = socket;
          return socket;
        });
    return await _bounded(connecting, connectTimeout);
  }

  @override
  Future<ServerHostKey> probe(ServerEndpoint endpoint) async {
    ServerHostKey? received;
    try {
      final socket = await _openSocket(endpoint);
      _ensureOpen();
      final client = _clientFactory(
        socket,
        username: '',
        verifyHostKey: (type, fingerprint) {
          if (_closed) return false;
          received = ServerHostKey(
            endpoint: endpoint,
            type: type,
            fingerprint: utf8.decode(fingerprint),
          );
          return false;
        },
        handshakeTimeout: handshakeTimeout,
        authTimeout: authTimeout,
      );
      _client = client;
      client.done.ignore();
      try {
        await _bounded(client.authenticated, handshakeTimeout);
      } on Object {
        if (received == null || _closed) rethrow;
      }
      if (received == null) {
        throw const ServerConnectionException(
          ServerConnectionError.hostKeyMismatch,
        );
      }
      return received!;
    } on Object catch (error) {
      throw _safeError(error);
    } finally {
      await close();
    }
  }

  Future<List<SSHKeyPair>> _decode(
    String privateKey,
    String? passphrase,
  ) async {
    if (utf8.encode(privateKey).length > 64 * 1024 ||
        (passphrase != null && utf8.encode(passphrase).length > 4096)) {
      throw const ServerConnectionException(ServerConnectionError.invalidKey);
    }
    _ensureOpen();
    final port = ReceivePort();
    _keyPort = port;
    try {
      final decoding = _bounded(port.first, decodeTimeout)..ignore();
      final worker = await Isolate.spawn(_decodePrivateKey, (
        port.sendPort,
        privateKey,
        passphrase,
      ));
      if (_closed) {
        worker.kill(priority: Isolate.immediate);
        _ensureOpen();
      }
      _worker = worker;
      final result = await decoding;
      if (result is ServerConnectionError) {
        throw ServerConnectionException(result);
      }
      final keys = result! as List<SSHKeyPair>;
      if (keys.isEmpty) {
        throw const ServerConnectionException(ServerConnectionError.invalidKey);
      }
      return keys;
    } finally {
      _worker?.kill(priority: Isolate.immediate);
      _worker = null;
      port.close();
      _keyPort = null;
    }
  }

  @override
  Future<ServerConnectionSession> connect({
    required ServerDraft credentials,
    required ServerHostKey trustedHostKey,
    String? passphrase,
  }) async {
    String? selectedPassword;
    try {
      _ensureOpen();
      final endpoint = ServerEndpoint(
        ip: credentials.ip,
        port: int.parse(credentials.port.trim()),
      );
      if (!trustedHostKey.endpoint.matches(endpoint)) {
        throw const ServerConnectionException(
          ServerConnectionError.hostKeyMismatch,
        );
      }
      List<SSHKeyPair>? identities;
      if (credentials.authMethod == ServerAuthMethod.ssh) {
        identities = await _decode(credentials.sshPrivateKey!, passphrase);
      } else {
        selectedPassword = credentials.password;
      }
      final socket = await _openSocket(endpoint);
      _ensureOpen();
      final client = _clientFactory(
        socket,
        username: credentials.user,
        verifyHostKey: (type, fingerprint) =>
            !_closed &&
            trustedHostKey.matches(
              ServerHostKey(
                endpoint: endpoint,
                type: type,
                fingerprint: utf8.decode(fingerprint),
              ),
            ),
        passwordRequest: credentials.authMethod == ServerAuthMethod.password
            ? () => selectedPassword
            : null,
        identities: identities,
        handshakeTimeout: handshakeTimeout,
        authTimeout: authTimeout,
      );
      _client = client;
      client.done.ignore();
      await _bounded(client.authenticated, handshakeTimeout + authTimeout);
      _ensureOpen();
      _authenticated = true;
      unawaited(
        client.done.then(
          (_) {
            if (!_done.isCompleted) _done.complete();
            unawaited(close());
          },
          onError: (Object error, StackTrace stack) {
            if (!_done.isCompleted) _done.completeError(_safeError(error));
            unawaited(close());
          },
        ),
      );
      return this;
    } on Object catch (error) {
      await close();
      throw _safeError(error);
    } finally {
      selectedPassword = null;
    }
  }

  @override
  Future<ServerRebootOutcome> reboot({String? sudoPassword}) async {
    _ensureOpen();
    if (_rebootStarted || !_authenticated || _operationActive) {
      throw const ServerConnectionException(
        ServerConnectionError.rebootRejected,
      );
    }
    if (sudoPassword != null && !ServerSudoPassword.isValid(sudoPassword)) {
      throw const ServerConnectionException(
        ServerConnectionError.invalidSudoPassword,
      );
    }
    _rebootStarted = true;
    _operationActive = true;
    final elapsed = Stopwatch()..start();
    final payload = sudoPassword == null
        ? null
        : Uint8List.fromList(utf8.encode('$sudoPassword\n'));
    try {
      final command = sudoPassword == null
          ? rebootCommand
          : passwordRebootCommand;
      final executing = _client!.execute(command).then((channel) {
        if (_closed) {
          channel.close();
          throw const ServerConnectionException(
            ServerConnectionError.unreachable,
          );
        }
        _channel = channel;
        return channel;
      });
      final channel = await _bounded(executing, rebootTimeout);
      Future<void>? sending;
      if (payload != null) {
        final input = payload;
        sending = () async {
          try {
            channel.write(input);
            await channel.stdin.close();
          } on Object {
            return;
          }
        }()..ignore();
      }
      var byteCount = 0;
      void consume(Uint8List chunk) {
        byteCount += chunk.length;
        if (byteCount > 8 * 1024) {
          throw StateError('Reboot output limit exceeded');
        }
      }

      await _bounded(
        Future.wait<void>([
          channel.stdout.forEach(consume),
          channel.stderr.forEach(consume),
          channel.done,
          if (sending != null) Future.any<void>([sending, channel.done]),
        ], eagerError: true),
        rebootTimeout - elapsed.elapsed,
      );
      if (channel.exitSignal != null || channel.exitCode == null) {
        return ServerRebootOutcome.unconfirmed;
      }
      if (channel.exitCode == 0) return ServerRebootOutcome.accepted;
      throw ServerConnectionException(
        channel.exitCode == 70 || channel.exitCode == 71
            ? ServerConnectionError.rebootUnsupported
            : ServerConnectionError.rebootRejected,
      );
    } on ServerConnectionException catch (error) {
      if (error.code == ServerConnectionError.rebootUnsupported ||
          error.code == ServerConnectionError.rebootRejected &&
              _channel?.exitCode != null &&
              _channel?.exitSignal == null) {
        rethrow;
      }
      return ServerRebootOutcome.unconfirmed;
    } on Object {
      return ServerRebootOutcome.unconfirmed;
    } finally {
      payload?.fillRange(0, payload.length, 0);
      await close();
    }
  }

  @override
  Future<SshCommandResult> executeCommand(
    String command, {
    required Duration timeout,
    int maxOutputBytes = 65536,
    Uint8List? stdin,
  }) async {
    if (_closed || !_authenticated || _client == null) {
      throw const SshCommandException(SshCommandError.unavailable);
    }
    if (_operationActive) {
      throw const SshCommandException(SshCommandError.busy);
    }
    if (command.isEmpty ||
        timeout <= Duration.zero ||
        timeout > const Duration(minutes: 10) ||
        maxOutputBytes <= 0 ||
        maxOutputBytes > 1024 * 1024 ||
        (stdin?.length ?? 0) > 65536) {
      throw const SshCommandException(SshCommandError.invalidRequest);
    }
    _operationActive = true;
    SSHSession? channel;
    var expired = false;
    var submitted = false;
    final payload = stdin == null ? null : Uint8List.fromList(stdin);
    final output = BytesBuilder(copy: false);
    final errors = BytesBuilder(copy: false);
    var count = 0;
    void consume(Uint8List chunk, BytesBuilder target) {
      final remaining = maxOutputBytes - count;
      if (remaining > 0) {
        target.add(
          chunk.length <= remaining ? chunk : chunk.sublist(0, remaining),
        );
      }
      count += chunk.length;
      if (count > maxOutputBytes) {
        throw const SshCommandException(SshCommandError.outputLimit);
      }
    }

    try {
      return await _bounded(() async {
        submitted = true;
        channel = await _client!.execute(command);
        if (expired || _closed) {
          channel!.close();
          throw const SshCommandException(SshCommandError.unavailable);
        }
        _channel = channel;
        if (payload != null) channel!.write(payload);
        final sending = channel!.stdin.close()..ignore();
        await Future.wait<void>([
          channel!.stdout.forEach((chunk) => consume(chunk, output)),
          channel!.stderr.forEach((chunk) => consume(chunk, errors)),
          channel!.done,
          Future.any<void>([sending, channel!.done]),
        ], eagerError: true);
        if (channel!.exitSignal != null ||
            channel!.exitCode == null ||
            _closed) {
          throw const SshCommandException(SshCommandError.unconfirmed);
        }
        return SshCommandResult(
          exitCode: channel!.exitCode!,
          stdout: utf8.decode(output.toBytes(), allowMalformed: true),
          stderr: utf8.decode(errors.toBytes(), allowMalformed: true),
        );
      }(), timeout);
    } on Object catch (error) {
      expired = true;
      await close();
      throw SshCommandException(
        switch (error) {
          SshCommandException() => error.code,
          TimeoutException() => SshCommandError.timeout,
          _ => SshCommandError.unconfirmed,
        },
        stderr: utf8.decode(errors.toBytes(), allowMalformed: true),
        submitted: submitted,
      );
    } finally {
      expired = true;
      payload?.fillRange(0, payload.length, 0);
      if (identical(_channel, channel)) _channel = null;
      if (!_closed) channel?.close();
      _operationActive = false;
    }
  }

  static ServerConnectionException _safeError(Object error) {
    if (error is ServerConnectionException) return error;
    if (error is TimeoutException ||
        error is SSHHandshakeError && error.message == 'Handshake timed out' ||
        error is SSHAuthAbortError &&
            error.message == 'Authentication timed out') {
      return const ServerConnectionException(ServerConnectionError.timeout);
    }
    if (error is SSHHostkeyError ||
        error is SSHAuthAbortError && error.reason is SSHHostkeyError) {
      return const ServerConnectionException(
        ServerConnectionError.hostKeyMismatch,
      );
    }
    if (error is SSHAuthError) {
      return const ServerConnectionException(
        ServerConnectionError.authentication,
      );
    }
    return const ServerConnectionException(ServerConnectionError.unreachable);
  }

  @override
  Future<void> close() => _closeFuture ??= _close();

  Future<void> _close() async {
    _closed = true;
    _authenticated = false;
    if (!_cancelled.isCompleted) _cancelled.complete();
    _worker?.kill(priority: Isolate.immediate);
    _worker = null;
    _keyPort?.close();
    _keyPort = null;
    final channel = _channel;
    final client = _client;
    final socket = _socket;
    _channel = null;
    _client = null;
    _socket = null;
    try {
      final closing = client?.close();
      socket?.destroy();
      channel?.close();
      await closing?.timeout(closeTimeout);
    } on Object {
      return;
    } finally {
      if (!_done.isCompleted) _done.complete();
    }
  }
}
