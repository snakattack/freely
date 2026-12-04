import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/core/ssh/ssh_command_executor.dart';
import 'package:freely/features/servers/application/server_connection_controller.dart';
import 'package:freely/features/servers/application/server_providers.dart';
import 'package:freely/features/servers/application/servers_controller.dart';
import 'package:freely/features/servers/data/dart_ssh_server_transport.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/domain/server_repository.dart';
import 'package:freely/features/servers/domain/server_sudo_password.dart';

const _secret = '  synthetic-password-sentinel\n ';
const _fingerprint = 'SHA256:j/yNePTnbyLwXQpZqDnGKuwlwoZOf0FsRGpwuyFGZpQ';
const _passwordDraft = ServerDraft(
  name: 'Synthetic node',
  ip: '192.0.2.1',
  port: '22',
  user: 'operator',
  authMethod: ServerAuthMethod.password,
  password: _secret,
);

ServerHostKey _key({String fingerprint = _fingerprint}) => ServerHostKey(
  endpoint: ServerEndpoint(ip: '192.0.2.1', port: 22),
  type: 'ssh-ed25519',
  fingerprint: fingerprint,
);

Matcher _error(ServerConnectionError code) => isA<ServerConnectionException>()
    .having((error) => error.code, 'safe code', code);

class _Socket extends Fake implements SSHSocket {
  int destroys = 0;
  @override
  void destroy() => destroys++;
}

class _Signal extends Fake implements SSHSessionExitSignal;

class _Input extends Fake implements StreamSink<Uint8List> {
  bool closed = false;
  Completer<void>? closeGate;
  @override
  Future<void> close() async {
    closed = true;
    await closeGate?.future;
  }
}

class _Channel extends Fake implements SSHSession {
  new({
    String? output,
    List<int>? outputBytes,
    List<int>? stderr,
    this.status = 0,
    bool pending = false,
    this.signal = false,
    this.ignoreEof = false,
  }) {
    if (!pending) {
      stdoutController.add(
        Uint8List.fromList(outputBytes ?? utf8.encode(output ?? '')),
      );
      stderrController.add(Uint8List.fromList(stderr ?? []));
      unawaited(stdoutController.close());
      unawaited(stderrController.close());
      completion.complete();
    }
  }
  final stdoutController = StreamController<Uint8List>();
  final stderrController = StreamController<Uint8List>();
  final completion = Completer<void>();
  final int? status;
  final bool signal;
  final bool ignoreEof;
  int forcedCloses = 0;
  int closes = 0;
  final input = _Input();
  Uint8List? payload;
  List<int>? sentBytes;
  int flushCalls = 0;
  bool writeFails = false;
  @override
  StreamSink<Uint8List> get stdin => input;
  @override
  void write(Uint8List bytes) {
    if (writeFails) throw StateError(_secret);
    payload = bytes;
    sentBytes = List.of(bytes);
  }

  @override
  Future<void> flush() async {
    flushCalls++;
    throw StateError('StreamSink is bound to a stream');
  }

  @override
  Stream<Uint8List> get stdout => stdoutController.stream;
  @override
  Stream<Uint8List> get stderr => stderrController.stream;
  @override
  Future<void> get done => completion.future;
  @override
  int? get exitCode => status;
  @override
  SSHSessionExitSignal? get exitSignal => signal ? _Signal() : null;
  @override
  void close() {
    closes++;
    if (ignoreEof) return;
    _finish();
  }

  void forceClose() {
    forcedCloses++;
    _finish();
  }

  void _finish() {
    if (!stdoutController.isClosed) unawaited(stdoutController.close());
    if (!stderrController.isClosed) unawaited(stderrController.close());
    if (!completion.isCompleted) completion.complete();
  }
}

class _Client extends Fake implements SSHClient {
  final auth = Completer<void>();
  final completion = Completer<void>();
  _Channel? channel;
  _Channel? osChannel;
  Completer<SSHSession>? osExecuteGate;
  int osReads = 0;
  final executed = <String>[];
  Completer<SSHSession>? executeGate;
  Completer<void>? channelOpenGate;
  final terminated = Completer<void>();
  final closeStarted = Completer<void>();
  int wireExecutions = 0;
  _Socket? wireSocket;
  Completer<void>? closeGate;
  int closes = 0;
  int commands = 0;
  @override
  Future<void> get authenticated => auth.future;
  @override
  Future<void> get done => completion.future;
  @override
  Future<SSHSession> execute(
    String command, {
    SSHPtyConfig? pty,
    SSHX11Config? x11,
    Map<String, String>? environment,
  }) async {
    expect(
      command,
      anyOf(
        DartSshServerTransport.rebootCommand,
        DartSshServerTransport.passwordRebootCommand,
        DartSshServerTransport.operatingSystemCommand,
        'synthetic command',
      ),
    );
    executed.add(command);
    expect(pty, isNull);
    expect(x11, isNull);
    expect(environment, isNull);
    if (channelOpenGate != null) {
      await Future.any<void>([
        channelOpenGate!.future,
        terminated.future.then((_) => throw StateError('SSH client closed')),
      ]);
    }
    if (terminated.isCompleted || wireSocket!.destroys > 0) {
      throw StateError('SSH client closed');
    }
    wireExecutions++;
    if (command == DartSshServerTransport.operatingSystemCommand) {
      osReads++;
      if (osExecuteGate != null) return await osExecuteGate!.future;
      return osChannel ??= _Channel(
        output: 'FREELY_LINUX\nPRETTY_NAME="Synthetic Linux 1"\n',
      );
    }
    commands++;
    return executeGate == null
        ? channel ??= _Channel()
        : await executeGate!.future;
  }

  @override
  Future<void> close() async {
    closes++;
    if (!closeStarted.isCompleted) closeStarted.complete();
    if (!terminated.isCompleted) terminated.complete();
    channel?.forceClose();
    osChannel?.forceClose();
    if (!completion.isCompleted) completion.complete();
    await closeGate?.future;
  }
}

class _Harness {
  final socket = _Socket();
  final client = _Client();
  final order = <String>[];
  Completer<SSHSocket>? socketGate;
  Object? authError;
  bool pendingAuth = false;
  bool malformedFingerprint = false;
  String fingerprint = _fingerprint;
  SSHPasswordRequestHandler? password;
  List<SSHKeyPair>? identities;
  int sockets = 0;

  DartSshServerTransport transport({
    Duration timeout = const Duration(milliseconds: 100),
    Duration decodeTimeout = const Duration(seconds: 15),
  }) => DartSshServerTransport(
    socketConnector: (host, port, {timeout}) async {
      sockets++;
      expect(host, '192.0.2.1');
      expect(port, 22);
      return socketGate == null ? socket : await socketGate!.future;
    },
    clientFactory:
        (
          socket, {
          required username,
          required verifyHostKey,
          required handshakeTimeout,
          required authTimeout,
          passwordRequest,
          identities,
        }) {
          client.wireSocket = this.socket;
          password = passwordRequest;
          this.identities = identities;
          unawaited(
            Future<void>(() async {
              try {
                order.add('hostKey');
                final accepted = await verifyHostKey(
                  'ssh-ed25519',
                  Uint8List.fromList(
                    utf8.encode(
                      malformedFingerprint ? 'MD5:00:00' : fingerprint,
                    ),
                  ),
                );
                if (!accepted) {
                  final failure = SSHAuthAbortError(
                    'synthetic rejection $_secret',
                    SSHHostkeyError('key rejected'),
                  );
                  client.auth.completeError(failure);
                  client.completion.completeError(failure);
                  return;
                }
                if (pendingAuth) return;
                order.add('credentials');
                if (passwordRequest != null) {
                  expect(await passwordRequest(), _secret);
                }
                if (authError != null) {
                  client.auth.completeError(authError!);
                  client.completion.completeError(authError!);
                } else {
                  client.auth.complete();
                }
              } on Object catch (error) {
                if (!client.auth.isCompleted) client.auth.completeError(error);
                if (!client.completion.isCompleted) {
                  client.completion.completeError(error);
                }
              }
            }),
          );
          return client;
        },
    decodeTimeout: decodeTimeout,
    connectTimeout: timeout,
    handshakeTimeout: timeout,
    authTimeout: timeout,
    rebootTimeout: timeout,
    operatingSystemTimeout: timeout,
    closeTimeout: const Duration(milliseconds: 10),
  );
}

class _ControllerStorage extends Fake implements ServerRepository {
  final server = Server(
    id: 1,
    name: 'Synthetic',
    ip: '192.0.2.1',
    port: 22,
    user: 'operator',
    authMethod: ServerAuthMethod.password,
    createdAt: DateTime.utc(2026, 10),
    updatedAt: DateTime.utc(2026, 10),
  );
  @override
  Future<List<Server>> listServers() async => [server];
  @override
  Future<ServerHostKey?> readHostKey(ServerEndpoint endpoint) async => _key();
  @override
  Future<ServerDraft> readServerDraft(
    int id, {
    DateTime? expectedUpdatedAt,
  }) async => _passwordDraft;
  @override
  Future<void> close() async {}
}

void main() {
  group('neutral command lifecycle', () {
    Future<DartSshServerTransport> connected(_Harness harness) async {
      final transport = harness.transport();
      await transport.connect(
        credentials: _passwordDraft,
        trustedHostKey: _key(),
      );
      addTearDown(transport.close);
      return transport;
    }

    test('pre-auth and closed reject without sending', () async {
      final harness = _Harness()..pendingAuth = true;
      final transport = harness.transport();
      final connecting = transport.connect(
        credentials: _passwordDraft,
        trustedHostKey: _key(),
      );
      await Future<void>.delayed(Duration.zero);
      await expectLater(
        transport.executeCommand(
          'synthetic command',
          timeout: const Duration(seconds: 1),
        ),
        throwsA(isA<SshCommandException>()),
      );
      expect(harness.client.executed, isEmpty);
      await transport.close();
      await expectLater(connecting, throwsA(isA<ServerConnectionException>()));
      await expectLater(
        transport.executeCommand(
          'synthetic command',
          timeout: const Duration(seconds: 1),
        ),
        throwsA(isA<SshCommandException>()),
      );
    });
    test('output exit and copied stdin cleanup without flush', () async {
      final harness = _Harness()
        ..client.channel = _Channel(
          output: 'output',
          stderr: utf8.encode('error'),
          status: 3,
        );
      final transport = await connected(harness);
      final input = Uint8List.fromList(utf8.encode('synthetic\n'));
      final result = await transport.executeCommand(
        'synthetic command',
        timeout: const Duration(seconds: 1),
        stdin: input,
      );
      expect(result.exitCode, 3);
      expect(result.stdout, 'output');
      expect(result.stderr, 'error');
      expect(harness.client.channel!.sentBytes, input);
      expect(
        harness.client.channel!.payload!.every((byte) => byte == 0),
        isTrue,
      );
      expect(harness.client.channel!.input.closed, isTrue);
      expect(harness.client.channel!.flushCalls, 0);
      expect(harness.client.channel!.closes, 1);
      expect(harness.client.closes, 0);
      expect(harness.socket.destroys, 0);
      harness.client.channel = _Channel();
      expect(
        (await transport.executeCommand(
          'synthetic command',
          timeout: const Duration(seconds: 1),
        )).exitCode,
        0,
      );
    });
    test('stdin write failure is unconfirmed with safe exception', () async {
      final harness = _Harness()
        ..client.channel = (_Channel()..writeFails = true);
      final transport = await connected(harness);
      await expectLater(
        transport.executeCommand(
          'synthetic command',
          timeout: const Duration(seconds: 1),
          stdin: Uint8List.fromList([1]),
        ),
        throwsA(
          isA<SshCommandException>()
              .having(
                (error) => error.code,
                'code',
                SshCommandError.unconfirmed,
              )
              .having(
                (error) => error.toString().contains(_secret),
                'safe exception',
                false,
              ),
        ),
      );
      expect(harness.client.channel!.closes, 1);
    });
    test(
      'pending stdin EOF does not wait beyond verified command completion',
      () async {
        final channel = _Channel()..input.closeGate = Completer<void>();
        final harness = _Harness()..client.channel = channel;
        final transport = await connected(harness);
        final result = await transport.executeCommand(
          'synthetic command',
          timeout: const Duration(milliseconds: 15),
          stdin: Uint8List.fromList([1]),
        );
        expect(result.exitCode, 0);
        expect(channel.payload!.every((byte) => byte == 0), isTrue);
        channel.input.closeGate!.complete();
      },
    );
    for (final condition in [
      'timeout',
      'disconnect',
      'signal',
      'no-status',
      'overflow',
    ]) {
      test('failure cleanup $condition', () async {
        final harness = _Harness()
          ..client.channel = _Channel(
            pending: condition == 'timeout' || condition == 'disconnect',
            signal: condition == 'signal',
            status: condition == 'no-status' ? null : 0,
            stderr: utf8.encode(
              condition == 'overflow' ? '123456789' : 'error',
            ),
          );
        final transport = await connected(harness);
        final executing = transport.executeCommand(
          'synthetic command',
          timeout: const Duration(milliseconds: 15),
          maxOutputBytes: condition == 'overflow' ? 4 : 64,
        );
        if (condition == 'disconnect') harness.client.completion.complete();
        await expectLater(
          executing,
          throwsA(
            isA<SshCommandException>()
                .having((e) => e.submitted, 'submitted', true)
                .having(
                  (e) => e.stderr.length,
                  'bounded',
                  lessThanOrEqualTo(64),
                ),
          ),
        );
        expect(harness.client.channel!.closes, greaterThanOrEqualTo(1));
        expect(harness.socket.destroys, 1);
        expect(harness.client.closes, 1);
        await expectLater(
          transport.executeCommand(
            'synthetic command',
            timeout: const Duration(seconds: 1),
          ),
          throwsA(
            isA<SshCommandException>().having(
              (error) => error.code,
              'closed session',
              SshCommandError.unavailable,
            ),
          ),
        );
      });
    }
    test(
      'deadline during channel-open cancels waiter before late sendExec',
      () async {
        final harness = _Harness()
          ..client.channelOpenGate = Completer<void>()
          ..client.closeGate = Completer<void>();
        final transport = await connected(harness);
        final executing = transport.executeCommand(
          'synthetic command',
          timeout: const Duration(milliseconds: 15),
        );
        expect(harness.client.executed, ['synthetic command']);
        expect(harness.client.wireExecutions, 0);
        await expectLater(
          executing,
          throwsA(
            isA<SshCommandException>().having(
              (error) => error.code,
              'timeout',
              SshCommandError.timeout,
            ),
          ),
        );
        expect(harness.socket.destroys, 1);
        expect(harness.client.terminated.isCompleted, isTrue);
        harness.client.channelOpenGate!.complete();
        await Future<void>.delayed(Duration.zero);
        expect(harness.client.wireExecutions, 0);
        await expectLater(
          transport.executeCommand(
            'synthetic command',
            timeout: const Duration(seconds: 1),
          ),
          throwsA(
            isA<SshCommandException>().having(
              (error) => error.code,
              'closed session',
              SshCommandError.unavailable,
            ),
          ),
        );
        expect(harness.client.executed.length, 1);
        harness.client.closeGate!.complete();
      },
    );
    test('timeout forces peer that never responds to EOF '
        'and bounds hanging client close', () async {
      final channel = _Channel(pending: true, ignoreEof: true);
      final harness = _Harness()
        ..client.channel = channel
        ..client.closeGate = Completer<void>();
      final transport = await connected(harness);
      final completed = transport.done;
      final elapsed = Stopwatch()..start();
      final executing = transport.executeCommand(
        'synthetic command',
        timeout: const Duration(milliseconds: 15),
        stdin: Uint8List.fromList([1]),
      );
      await harness.client.closeStarted.future.timeout(
        const Duration(seconds: 1),
      );
      expect(harness.socket.destroys, 1);
      expect(harness.client.closeGate!.isCompleted, isFalse);
      await expectLater(executing, throwsA(isA<SshCommandException>()));
      expect(elapsed.elapsed, lessThan(const Duration(seconds: 1)));
      expect(channel.input.closed, isTrue);
      expect(channel.closes, 1);
      expect(channel.forcedCloses, 1);
      expect(channel.stdoutController.isClosed, isTrue);
      expect(channel.stderrController.isClosed, isTrue);
      expect(channel.completion.isCompleted, isTrue);
      expect(channel.payload!.every((byte) => byte == 0), isTrue);
      expect(harness.socket.destroys, 1);
      await completed;
      await expectLater(
        transport.executeCommand(
          'synthetic command',
          timeout: const Duration(seconds: 1),
        ),
        throwsA(
          isA<SshCommandException>().having(
            (error) => error.code,
            'closed session',
            SshCommandError.unavailable,
          ),
        ),
      );
      expect(harness.client.executed.length, 1);
      harness.client.closeGate!.complete();
    });
    test('late channel closes after timeout', () async {
      final harness = _Harness()..client.executeGate = Completer<SSHSession>();
      final transport = await connected(harness);
      await expectLater(
        transport.executeCommand(
          'synthetic command',
          timeout: const Duration(milliseconds: 10),
        ),
        throwsA(isA<SshCommandException>()),
      );
      final channel = _Channel();
      harness.client.executeGate!.complete(channel);
      await Future<void>.delayed(Duration.zero);
      expect(channel.closes, 1);
    });
    test(
      'command owns shared channel and excludes OS/reboot/execute',
      () async {
        final harness = _Harness()..client.channel = _Channel(pending: true);
        final transport = await connected(harness);
        final executing = transport.executeCommand(
          'synthetic command',
          timeout: const Duration(milliseconds: 20),
        );
        expect(await transport.readOperatingSystem(), isNull);
        await expectLater(
          transport.reboot(),
          throwsA(_error(ServerConnectionError.rebootRejected)),
        );
        await expectLater(
          transport.executeCommand(
            'synthetic command',
            timeout: const Duration(seconds: 1),
          ),
          throwsA(
            isA<SshCommandException>().having(
              (e) => e.code,
              'code',
              SshCommandError.busy,
            ),
          ),
        );
        await expectLater(executing, throwsA(isA<SshCommandException>()));
        expect(harness.client.executed.length, 1);
      },
    );
    test(
      'OS owns shared channel until cancellation; late channel closes',
      () async {
        final harness = _Harness()
          ..client.osExecuteGate = Completer<SSHSession>();
        final transport = await connected(harness);
        final reading = transport.readOperatingSystem();
        await expectLater(
          transport.executeCommand(
            'synthetic command',
            timeout: const Duration(seconds: 1),
          ),
          throwsA(
            isA<SshCommandException>().having(
              (e) => e.code,
              'code',
              SshCommandError.busy,
            ),
          ),
        );
        await transport.close();
        expect(await reading, isNull);
        final channel = _Channel();
        harness.client.osExecuteGate!.complete(channel);
        await Future<void>.delayed(Duration.zero);
        expect(channel.closes, 1);
      },
    );
  });
  test(
    'late OS channel after deadline closes while verified SSH stays usable',
    () async {
      final harness = _Harness();
      harness.client.osExecuteGate = Completer<SSHSession>();
      final transport = harness.transport(
        timeout: const Duration(milliseconds: 20),
      );
      await transport.connect(
        credentials: _passwordDraft,
        trustedHostKey: _key(),
      );
      expect(await transport.readOperatingSystem(), isNull);
      final late = _Channel(output: 'FREELY_LINUX\nNAME=Late');
      harness.client.osExecuteGate!.complete(late);
      await Future<void>.delayed(Duration.zero);
      expect(late.closes, 1);
      expect(harness.client.closes, 0);
      expect(await transport.reboot(), ServerRebootOutcome.accepted);
      expect(harness.client.commands, 1);
    },
  );

  test(
    'repeat OS reads keep live session and use fixed safe command',
    () async {
      final harness = _Harness();
      final transport = harness.transport();
      await transport.connect(
        credentials: _passwordDraft,
        trustedHostKey: _key(),
      );
      expect(await transport.readOperatingSystem(), 'Synthetic Linux 1');
      harness.client.osChannel = _Channel(
        output: 'FREELY_LINUX\nPRETTY_NAME="Synthetic Linux 2"\n',
      );
      expect(await transport.readOperatingSystem(), 'Synthetic Linux 2');
      expect(harness.client.osReads, 2);
      expect(harness.client.commands, 0);
      expect(harness.client.closes, 0);
      expect(harness.client.osChannel!.closes, 1);
      expect(
        DartSshServerTransport.operatingSystemCommand,
        isNot(contains('source')),
      );
      expect(
        DartSshServerTransport.operatingSystemCommand,
        isNot(contains('eval')),
      );
      await transport.close();
    },
  );
  for (final linuxMarker in [false, true]) {
    test('malformed OS UTF8 preserves verified Linux $linuxMarker', () async {
      final harness = _Harness();
      final info = _Channel(
        outputBytes: [
          ...utf8.encode(linuxMarker ? 'FREELY_LINUX\n' : 'OTHER\n'),
          0xff,
        ],
      );
      harness.client.osChannel = info;
      final transport = harness.transport();
      await transport.connect(
        credentials: _passwordDraft,
        trustedHostKey: _key(),
      );
      expect(
        await transport.readOperatingSystem(),
        linuxMarker ? 'Linux' : null,
      );
      expect(info.closes, 1);
      expect(harness.client.closes, 0);
      expect(harness.socket.destroys, 0);
      harness.client.osChannel = _Channel(
        output: 'FREELY_LINUX\nPRETTY_NAME="Synthetic Linux 1"\n',
      );
      expect(await transport.readOperatingSystem(), 'Synthetic Linux 1');
      expect(harness.client.osReads, 2);
      expect(await transport.reboot(), ServerRebootOutcome.accepted);
      expect(harness.client.commands, 1);
    });
  }
  for (final scenario in [
    'missing',
    'malformed',
    'stderr',
    'timeout',
    'cap',
    'cancel',
  ]) {
    test('OS read safe fallback and cleanup $scenario', () async {
      final harness = _Harness();
      harness.client.osChannel = switch (scenario) {
        'missing' => _Channel(output: 'FREELY_LINUX\n', status: 1),
        'malformed' => _Channel(
          output: 'FREELY_LINUX\nPRETTY_NAME="bad\u0000"',
        ),
        'stderr' => _Channel(
          output: 'FREELY_LINUX\n',
          stderr: utf8.encode(_secret),
        ),
        'cap' => _Channel(output: 'x' * 8193),
        _ => _Channel(pending: true, status: null),
      };
      final transport = harness.transport(
        timeout: const Duration(milliseconds: 20),
      );
      await transport.connect(
        credentials: _passwordDraft,
        trustedHostKey: _key(),
      );
      final reading = transport.readOperatingSystem();
      if (scenario == 'cancel') await transport.close();
      final result = await reading;
      expect(
        result,
        ['missing', 'malformed', 'stderr'].contains(scenario) ? 'Linux' : null,
      );
      expect(harness.client.osChannel!.closes, 1);
      if (scenario != 'cancel') expect(harness.client.closes, 0);
      expect(result, isNot(contains(_secret)));
      await transport.close();
    });
  }
  for (final password in [
    'x' * ServerSudoPassword.maxBytes,
    'ю' * (ServerSudoPassword.maxBytes ~/ 2),
  ]) {
    test(
      'sudo UTF8 boundary is transmitted length ${password.length}',
      () async {
        final harness = _Harness();
        final transport = harness.transport();
        await transport.connect(
          credentials: _passwordDraft,
          trustedHostKey: _key(),
        );
        expect(
          await transport.reboot(sudoPassword: password),
          ServerRebootOutcome.accepted,
        );
        expect(harness.client.commands, 1);
        expect(harness.client.channel!.sentBytes, utf8.encode('$password\n'));
      },
    );
  }
  for (final mode in ['normal', 'earlyClose', 'writeFailure']) {
    test(
      'sudo password stdin exact bytes cleanup and exit priority $mode',
      () async {
        const password = '  synthetic-sudo-юникод  ';
        final harness = _Harness();
        final channel = _Channel();
        if (mode == 'earlyClose') channel.input.closeGate = Completer<void>();
        if (mode == 'writeFailure') channel.writeFails = true;
        harness.client.channel = channel;
        final transport = harness.transport();
        await transport.connect(
          credentials: _passwordDraft,
          trustedHostKey: _key(),
        );
        expect(
          await transport.reboot(sudoPassword: password),
          ServerRebootOutcome.accepted,
        );
        expect(
          harness.client.executed.single,
          DartSshServerTransport.passwordRebootCommand,
        );
        expect(harness.client.executed.single, isNot(contains(password)));
        if (mode != 'writeFailure') {
          expect(channel.sentBytes, utf8.encode('$password\n'));
          expect(channel.payload!.every((byte) => byte == 0), isTrue);
        }
        channel.input.closeGate?.complete();
        await Future<void>.delayed(Duration.zero);
        expect(harness.client.commands, 1);
        expect(channel.flushCalls, 0);
        expect(harness.socket.destroys, 1);
        if (mode != 'writeFailure') expect(channel.input.closed, isTrue);
      },
    );
  }
  test(
    'sudo pending EOF obeys deadline without socket flush or retry',
    () async {
      final harness = _Harness();
      final channel = _Channel(pending: true, status: null);
      channel.input.closeGate = Completer<void>();
      harness.client.channel = channel;
      final transport = harness.transport(
        timeout: const Duration(milliseconds: 20),
      );
      await transport.connect(
        credentials: _passwordDraft,
        trustedHostKey: _key(),
      );
      expect(
        await transport.reboot(sudoPassword: ' synthetic '),
        ServerRebootOutcome.unconfirmed,
      );
      expect(harness.client.commands, 1);
      expect(channel.flushCalls, 0);
      expect(channel.input.closed, isTrue);
      expect(channel.sentBytes, utf8.encode(' synthetic \n'));
      expect(channel.payload!.every((byte) => byte == 0), isTrue);
      expect(harness.socket.destroys, 1);
      channel.input.closeGate!.complete();
    },
  );
  for (final password in [
    'bad\nline',
    'bad\rline',
    'bad\u0000line',
    'x' * (ServerSudoPassword.maxBytes + 1),
    '${'ю' * (ServerSudoPassword.maxBytes ~/ 2)}x',
  ]) {
    test(
      'invalid sudo line sends zero commands length ${password.length}',
      () async {
        final harness = _Harness();
        final transport = harness.transport();
        await transport.connect(
          credentials: _passwordDraft,
          trustedHostKey: _key(),
        );
        await expectLater(
          transport.reboot(sudoPassword: password),
          throwsA(_error(ServerConnectionError.invalidSudoPassword)),
        );
        expect(harness.client.commands, 0);
        await transport.close();
      },
    );
  }
  test(
    'sudo denial does not execute fallback or leak stderr password',
    () async {
      final harness = _Harness();
      harness.client.channel = _Channel(
        status: 1,
        stderr: utf8.encode(_secret),
      );
      final transport = harness.transport();
      await transport.connect(
        credentials: _passwordDraft,
        trustedHostKey: _key(),
      );
      await expectLater(
        transport.reboot(sudoPassword: 'synthetic-wrong-password'),
        throwsA(_error(ServerConnectionError.rebootRejected)),
      );
      expect(harness.client.commands, 1);
      expect(
        harness.client.executed.single,
        DartSshServerTransport.passwordRebootCommand,
      );
      expect(
        harness.client.channel!.payload!.every((byte) => byte == 0),
        isTrue,
      );
    },
  );

  test(
    'credential-free probe returns original SHA256 and closes before trust',
    () async {
      final harness = _Harness();
      final transport = harness.transport();
      final key = await transport.probe(_key().endpoint);
      expect(key.fingerprint, _fingerprint);
      expect(harness.password, isNull);
      expect(harness.identities, isNull);
      expect(harness.order, ['hostKey']);
      expect(harness.client.commands, 0);
      expect(harness.client.closes, 1);
      expect(harness.socket.destroys, 1);
      await transport.close();
      expect(harness.client.closes, 1);
    },
  );

  test(
    'matching pin verifies before password and clears it after auth',
    () async {
      final harness = _Harness();
      final transport = harness.transport();
      await transport.connect(
        credentials: _passwordDraft,
        trustedHostKey: _key(),
      );
      expect(harness.order, ['hostKey', 'credentials']);
      expect(harness.identities, isNull);
      expect(await harness.password!(), isNull);
      expect(harness.client.commands, 0);
      await transport.close();
      expect(harness.socket.destroys, 1);
    },
  );

  test('changed pin refuses auth and commands with safe error', () async {
    final harness = _Harness()
      ..fingerprint = 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
    final transport = harness.transport();
    await expectLater(
      transport.connect(credentials: _passwordDraft, trustedHostKey: _key()),
      throwsA(_error(ServerConnectionError.hostKeyMismatch)),
    );
    expect(harness.order, ['hostKey']);
    expect(harness.client.commands, 0);
    expect(await harness.password!(), isNull);
    expect(harness.socket.destroys, 1);
  });

  for (final kind in ['openssh', 'rsa', 'ec']) {
    for (final encrypted in [false, true]) {
      test(
        'synthetic $kind key encrypted=$encrypted has no auth fallback',
        () async {
          final pem = File(
            'test/fixtures/ssh/synthetic_$kind'
            '${encrypted ? '_encrypted' : ''}.pem',
          ).readAsStringSync();
          final draft = ServerDraft(
            name: 'Synthetic',
            ip: '192.0.2.1',
            port: '22',
            user: 'operator',
            authMethod: ServerAuthMethod.ssh,
            sshPrivateKey: pem,
            password: _secret,
          );
          final harness = _Harness();
          final transport = harness.transport();
          if (kind == 'ec' && encrypted) {
            await expectLater(
              transport.connect(
                credentials: draft,
                trustedHostKey: _key(),
                passphrase: 'synthetic-passphrase',
              ),
              throwsA(_error(ServerConnectionError.unsupportedKey)),
            );
            expect(harness.sockets, 0);
            return;
          }
          await transport.connect(
            credentials: draft,
            trustedHostKey: _key(),
            passphrase: encrypted ? 'synthetic-passphrase' : null,
          );
          expect(harness.password, isNull);
          expect(harness.identities, isNotEmpty);
          expect(harness.order, ['hostKey', 'credentials']);
          await transport.close();
        },
      );
    }
  }

  for (final passphrase in [null, 'incorrect-synthetic-passphrase']) {
    test(
      'encrypted key requires transient passphrase before TCP $passphrase',
      () async {
        final pem = File('test/fixtures/ssh/synthetic_openssh_encrypted.pem')
            .readAsStringSync();
        final draft = ServerDraft(
          name: 'Synthetic',
          ip: '192.0.2.1',
          port: '22',
          user: 'operator',
          authMethod: ServerAuthMethod.ssh,
          sshPrivateKey: pem,
        );
        final harness = _Harness();
        final transport = harness.transport();
        await expectLater(
          transport.connect(
            credentials: draft,
            trustedHostKey: _key(),
            passphrase: passphrase,
          ),
          throwsA(
            _error(
              passphrase == null
                  ? ServerConnectionError.passphraseRequired
                  : ServerConnectionError.invalidPassphrase,
            ),
          ),
        );
        expect(harness.sockets, 0);
      },
    );
  }

  for (final pem in [
    'invalid synthetic $_secret',
    'x' * 65537,
    '-----BEGIN PRIVATE KEY-----\nAQID\n-----END PRIVATE KEY-----',
  ]) {
    test(
      'invalid key is safe and opens no socket length=${pem.length}',
      () async {
        final harness = _Harness();
        final transport = harness.transport();
        final draft = ServerDraft(
          name: 'Synthetic',
          ip: '192.0.2.1',
          port: '22',
          user: 'operator',
          authMethod: ServerAuthMethod.ssh,
          sshPrivateKey: pem,
        );
        await expectLater(
          transport.connect(credentials: draft, trustedHostKey: _key()),
          throwsA(
            isA<ServerConnectionException>().having(
              (error) => error.toString(),
              'safe error',
              isNot(contains(_secret)),
            ),
          ),
        );
        expect(harness.sockets, 0);
      },
    );
  }

  test(
    'authentication failure consumes done error and never publishes secret',
    () async {
      final harness = _Harness()..authError = SSHAuthFailError(_secret);
      final transport = harness.transport();
      await expectLater(
        transport.connect(credentials: _passwordDraft, trustedHostKey: _key()),
        throwsA(_error(ServerConnectionError.authentication)),
      );
      expect(harness.client.closes, 1);
      expect(harness.socket.destroys, 1);
    },
  );

  test('cancel pending socket destroys late resource once', () async {
    final harness = _Harness()..socketGate = Completer<SSHSocket>();
    final transport = harness.transport();
    final connecting = transport.connect(
      credentials: _passwordDraft,
      trustedHostKey: _key(),
    );
    final checked = expectLater(
      connecting,
      throwsA(_error(ServerConnectionError.unreachable)),
    );
    await transport.close();
    harness.socketGate!.complete(harness.socket);
    await checked;
    await Future<void>.delayed(Duration.zero);
    expect(harness.socket.destroys, 1);
    expect(harness.order, isEmpty);
  });

  test('cancel pending auth closes resources and no command starts', () async {
    final harness = _Harness()..pendingAuth = true;
    final transport = harness.transport();
    final connecting = transport.connect(
      credentials: _passwordDraft,
      trustedHostKey: _key(),
    );
    final checked = expectLater(
      connecting,
      throwsA(_error(ServerConnectionError.unreachable)),
    );
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await transport.close();
    harness.client.auth.complete();
    await checked;
    expect(harness.client.commands, 0);
    expect(harness.client.closes, 1);
  });

  test('TCP timeout also destroys late socket', () async {
    final harness = _Harness()..socketGate = Completer<SSHSocket>();
    final transport = harness.transport(
      timeout: const Duration(milliseconds: 5),
    );
    await expectLater(
      transport.connect(credentials: _passwordDraft, trustedHostKey: _key()),
      throwsA(_error(ServerConnectionError.timeout)),
    );
    harness.socketGate!.complete(harness.socket);
    await Future<void>.delayed(Duration.zero);
    expect(harness.socket.destroys, 1);
  });

  test('auth timeout closes client and socket', () async {
    final harness = _Harness()..pendingAuth = true;
    final transport = harness.transport(
      timeout: const Duration(milliseconds: 5),
    );
    await expectLater(
      transport.connect(credentials: _passwordDraft, trustedHostKey: _key()),
      throwsA(_error(ServerConnectionError.timeout)),
    );
    expect(harness.client.closes, 1);
    expect(harness.socket.destroys, 1);
  });

  test(
    'successful reboot means accepted request and closes verified session',
    () async {
      final harness = _Harness();
      final transport = harness.transport();
      await transport.connect(
        credentials: _passwordDraft,
        trustedHostKey: _key(),
      );
      expect(harness.client.commands, 0);
      expect(await transport.reboot(), ServerRebootOutcome.accepted);
      expect(harness.client.commands, 1);
      expect(harness.client.closes, 1);
      expect(harness.socket.destroys, 1);
      await expectLater(
        transport.reboot(),
        throwsA(_error(ServerConnectionError.unreachable)),
      );
      expect(harness.client.commands, 1);
    },
  );

  for (final status in [1, 70, 71, 127]) {
    test('nonzero reboot status refuses safely $status', () async {
      final harness = _Harness();
      harness.client.channel = _Channel(status: status, output: _secret);
      final transport = harness.transport();
      await transport.connect(
        credentials: _passwordDraft,
        trustedHostKey: _key(),
      );
      await expectLater(
        transport.reboot(),
        throwsA(
          _error(
            status == 70 || status == 71
                ? ServerConnectionError.rebootUnsupported
                : ServerConnectionError.rebootRejected,
          ),
        ),
      );
      expect(harness.client.commands, 1);
      expect(harness.socket.destroys, 1);
      expect(harness.client.channel!.closes, 1);
    });
  }

  for (final scenario in [
    'missing',
    'signal',
    'timeout',
    'stdout',
    'stderr',
    'drop',
  ]) {
    test(
      'reboot outcome stays unconfirmed on $scenario without retry',
      () async {
        final harness = _Harness();
        harness.client.channel = switch (scenario) {
          'missing' => _Channel(status: null),
          'signal' => _Channel(signal: true),
          'timeout' || 'drop' => _Channel(pending: true, status: null),
          'stdout' => _Channel(output: 'x' * 8193),
          _ => _Channel(stderr: List.filled(8193, 120)),
        };
        final transport = harness.transport(
          timeout: const Duration(milliseconds: 30),
        );
        await transport.connect(
          credentials: _passwordDraft,
          trustedHostKey: _key(),
        );
        final rebooting = transport.reboot();
        if (scenario == 'drop') {
          harness.client.completion.completeError(StateError(_secret));
        }
        expect(await rebooting, ServerRebootOutcome.unconfirmed);
        expect(harness.client.commands, 1);
        expect(harness.socket.destroys, 1);
        expect(harness.client.closes, 1);
      },
    );
  }

  test(
    'duplicate pending reboot and late channel after cancellation',
    () async {
      final harness = _Harness();
      final transport = harness.transport();
      harness.client.executeGate = Completer<SSHSession>();
      await transport.connect(
        credentials: _passwordDraft,
        trustedHostKey: _key(),
      );
      final pending = transport.reboot();
      await expectLater(
        transport.reboot(),
        throwsA(_error(ServerConnectionError.rebootRejected)),
      );
      await transport.close();
      expect(await pending, ServerRebootOutcome.unconfirmed);
      final channel = _Channel();
      harness.client.executeGate!.complete(channel);
      await Future<void>.delayed(Duration.zero);
      expect(channel.closes, 1);
      expect(harness.client.commands, 1);
      expect(harness.socket.destroys, 1);
    },
  );

  test('bounded shutdown always destroys socket and is idempotent', () async {
    final harness = _Harness();
    final transport = harness.transport();
    harness.client.closeGate = Completer<void>();
    await transport.connect(
      credentials: _passwordDraft,
      trustedHostKey: _key(),
    );
    await transport.close();
    expect(harness.socket.destroys, 1);
    harness.client.closeGate!.complete();
    await transport.close();
    expect(harness.client.closes, 1);
  });

  test(
    'fixed Linux root-or-sudo command contains no secret or unsafe fallback',
    () {
      const command = DartSshServerTransport.rebootCommand;
      expect(command, contains('/usr/bin/uname -s'));
      expect(command, contains('= Linux ] || exit 70'));
      expect(command, contains('/usr/bin/id -u'));
      expect(command, contains('sudo -n -- /usr/bin/systemctl'));
      expect(
        command,
        contains('--no-ask-password --no-block --no-wall reboot'),
      );
      expect(command.split('exec /usr/bin/').length, 3);
      for (final forbidden in [
        _secret,
        'sudo -S',
        '--force',
        'source ',
        'eval ',
        'apt ',
        'curl ',
        'wget ',
        'sudoers',
        '/proc/stat',
        '/proc/meminfo',
      ]) {
        expect(command, isNot(contains(forbidden)));
      }
    },
  );

  for (final status in [0, 1, null]) {
    test(
      'controller preserves reboot result over session done status=$status',
      () async {
        final harness = _Harness();
        harness.client.channel = _Channel(status: status, output: _secret);
        final transport = harness.transport();
        final storage = _ControllerStorage();
        var attempts = 0;
        final container = ProviderContainer.test(
          overrides: [
            serverRepositoryFactoryProvider.overrideWithValue(
              () async => storage,
            ),
            serverConnectionTransportFactoryProvider.overrideWithValue(
              () => attempts++ == 0 ? _Harness().transport() : transport,
            ),
          ],
        );
        await container.read(serversControllerProvider.future);
        final provider = serverConnectionControllerProvider((
          serverId: 1,
          updatedAt: storage.server.updatedAt,
        ));
        container
          ..listen(serversControllerProvider, (_, next) {})
          ..listen(provider, (_, next) {});
        await container.read(provider.notifier).connect();
        expect(container.read(provider).connected, isTrue);
        await container
            .read(provider.notifier)
            .reboot(sudoPassword: 'synthetic-sudo-secret');
        await container.pump();
        final result = container.read(provider);
        expect(result.connected, isFalse);
        expect(
          result.rebootOutcome,
          status == 0
              ? ServerRebootOutcome.accepted
              : status == null
              ? ServerRebootOutcome.unconfirmed
              : null,
        );
        expect(
          result.error,
          status == 1 ? ServerConnectionError.rebootRejected : null,
        );
        expect(harness.client.commands, 1);
        expect(harness.socket.destroys, 1);
      },
    );
  }

  for (final cancel in [false, true]) {
    test('heavy synthetic key decoder is bounded cancel=$cancel', () async {
      final source = File('test/fixtures/ssh/synthetic_openssh_encrypted.pem')
          .readAsStringSync();
      final pairs = OpenSSHKeyPairs.decode(SSHPem.decode(source).content);
      final options = pairs.kdfOptions! as OpenSSHBcryptKdfOptions;
      final heavy = OpenSSHKeyPairs(
        cipherName: pairs.cipherName,
        kdfName: pairs.kdfName,
        kdfOptions: OpenSSHBcryptKdfOptions(options.salt, 1000000),
        publicKeys: pairs.publicKeys,
        privateKeyBlob: pairs.privateKeyBlob,
      ).toPem();
      final draft = ServerDraft(
        name: 'Synthetic',
        ip: '192.0.2.1',
        port: '22',
        user: 'operator',
        authMethod: ServerAuthMethod.ssh,
        sshPrivateKey: heavy,
      );
      final harness = _Harness();
      final transport = harness.transport(
        decodeTimeout: const Duration(milliseconds: 30),
      );
      final connecting = transport.connect(
        credentials: draft,
        trustedHostKey: _key(),
        passphrase: 'synthetic-passphrase',
      );
      final checked = expectLater(
        connecting,
        throwsA(
          _error(
            cancel
                ? ServerConnectionError.unreachable
                : ServerConnectionError.timeout,
          ),
        ),
      );
      if (cancel) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await transport.close();
      }
      await checked;
      expect(harness.sockets, 0);
      await transport.close();
    });
  }
  test(
    'corrupt plain OpenSSH key is invalid key without passphrase prompt',
    () async {
      final source = File('test/fixtures/ssh/synthetic_openssh.pem')
          .readAsStringSync();
      final pairs = OpenSSHKeyPairs.decode(SSHPem.decode(source).content);
      final invalid = Uint8List.fromList(pairs.privateKeyBlob);
      invalid[0] ^= 1;
      final malformed = OpenSSHKeyPairs.unencrypted(
        publicKeys: pairs.publicKeys,
        privateKeyBlob: invalid,
      ).toPem();
      final draft = ServerDraft(
        name: 'Synthetic',
        ip: '192.0.2.1',
        port: '22',
        user: 'operator',
        authMethod: ServerAuthMethod.ssh,
        sshPrivateKey: malformed,
      );
      final harness = _Harness();
      final transport = harness.transport();
      await expectLater(
        transport.connect(credentials: draft, trustedHostKey: _key()),
        throwsA(_error(ServerConnectionError.invalidKey)),
      );
      expect(harness.sockets, 0);
    },
  );
}
