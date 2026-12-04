import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:freely/core/ssh/ssh_command_executor.dart';
import 'package:freely/features/servers/application/server_providers.dart';
import 'package:freely/features/servers/application/servers_controller.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/servers/domain/server_connection_transport.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/domain/server_repository.dart';
import 'package:freely/features/servers/domain/server_sudo_password.dart';

final NotifierProviderFamily<
  ServerConnectionController,
  ServerConnectionState,
  ServerConnectionTarget
>
serverConnectionControllerProvider = NotifierProvider.autoDispose
    .family<
      ServerConnectionController,
      ServerConnectionState,
      ServerConnectionTarget
    >(ServerConnectionController.new);

class ServerConnectionController extends Notifier<ServerConnectionState> {
  new(this.target);

  final ServerConnectionTarget target;
  ServerConnectionTransport? _transport;
  ServerConnectionSession? _session;
  Server? _challengeRecord;
  ServerHostKey? _authenticatedKey;
  ServerHostKey? _confirmedHostKey;
  int _generation = 0;
  bool _rebootSubmitted = false;
  Future<void> _closing = Future<void>.value();

  int get sessionGeneration => _generation;

  @override
  ServerConnectionState build() {
    ref.onDispose(() {
      _generation++;
      unawaited(_closeResources());
    });
    ref.listen(serversControllerProvider, (_, next) {
      final current = next.asData?.value;
      final server = current?.servers
          .where((server) => server.id == target.serverId)
          .firstOrNull;
      if (server == null ||
          server.updatedAt != target.updatedAt ||
          current?.saving == true ||
          current?.deleting == true) {
        unawaited(disconnect());
      }
    });
    return const ServerConnectionState();
  }

  bool _current(int generation) => ref.mounted && generation == _generation;

  Server _currentServer() {
    final records = ref.read(serversControllerProvider).asData?.value;
    final server = records?.servers
        .where((server) => server.id == target.serverId)
        .firstOrNull;
    if (server == null ||
        server.updatedAt != target.updatedAt ||
        records?.saving == true ||
        records?.deleting == true) {
      throw const ServerRecordChangedException();
    }
    return server;
  }

  Future<void> connect() async {
    if (!ref.mounted ||
        state.busy ||
        state.phase == ServerConnectionPhase.connected) {
      return;
    }
    _confirmedHostKey = null;
    await _begin();
  }

  Future<void> submitPassphrase(String passphrase) async {
    if (!ref.mounted ||
        state.phase != ServerConnectionPhase.awaitingPassphrase) {
      return;
    }
    await _begin(passphrase: passphrase, expectedHostKey: _confirmedHostKey);
  }

  Future<void> trustHostKey() async {
    if (!ref.mounted || state.phase != ServerConnectionPhase.awaitingTrust) {
      return;
    }
    final challenge = state.hostKeyChallenge;
    final previous = state.previousHostKey;
    final server = _challengeRecord;
    if (challenge == null || server == null) return;
    final generation = ++_generation;
    state = const ServerConnectionState(
      phase: ServerConnectionPhase.connecting,
    );
    try {
      await _closeResources();
      if (!_current(generation)) return;
      _currentServer();
      final storage = ref.read(serversControllerProvider.notifier);
      if (previous == null) {
        await storage.trustHostKey(server, challenge);
      } else {
        await storage.replaceHostKey(server, previous, challenge);
      }
      if (!_current(generation)) return;
      _challengeRecord = null;
      _confirmedHostKey = challenge;
      await _begin(expectedHostKey: challenge);
    } on Object catch (error) {
      await _fail(generation, error);
    }
  }

  Future<void> _begin({
    String? passphrase,
    ServerHostKey? expectedHostKey,
  }) async {
    final generation = ++_generation;
    _challengeRecord = null;
    state = const ServerConnectionState(
      phase: ServerConnectionPhase.connecting,
    );
    await _closeResources();
    if (!_current(generation)) return;
    try {
      final server = _currentServer();
      final storage = ref.read(serversControllerProvider.notifier);
      final trusted = await storage.readHostKey(server);
      if (!_current(generation)) return;
      if (expectedHostKey != null &&
          (trusted == null ||
              !trusted.matches(expectedHostKey) ||
              trusted.type != expectedHostKey.type)) {
        throw const ServerHostKeyMismatchException();
      }
      final probe = ref.read(serverConnectionTransportFactoryProvider)();
      _transport = probe;
      final key = await probe.probe(
        ServerEndpoint(ip: server.ip, port: server.port),
      );
      if (!_current(generation)) return;
      await _closeResources();
      if (!_current(generation)) return;
      _currentServer();
      final currentPin = await storage.readHostKey(server);
      if (!_current(generation)) return;
      _currentServer();
      if ((trusted == null) != (currentPin == null) ||
          trusted != null &&
              (!trusted.matches(currentPin!) ||
                  trusted.type != currentPin.type)) {
        throw const ServerHostKeyMismatchException();
      }
      if (expectedHostKey != null &&
          (!key.matches(expectedHostKey) || key.type != expectedHostKey.type)) {
        throw const ServerHostKeyMismatchException();
      }
      if (trusted == null ||
          !trusted.matches(key) ||
          trusted.type != key.type) {
        _challengeRecord = server;
        state = ServerConnectionState(
          phase: ServerConnectionPhase.awaitingTrust,
          hostKeyChallenge: key,
          previousHostKey: trusted,
        );
        return;
      }
      final credentials = await storage.readConnectionDraft(server);
      if (!_current(generation)) return;
      await _verifyHostKey(generation, trusted);
      if (!_current(generation)) return;
      final transport = ref.read(serverConnectionTransportFactoryProvider)();
      _transport = transport;
      final session = await transport.connect(
        credentials: credentials,
        trustedHostKey: trusted,
        passphrase: passphrase,
      );
      if (!_current(generation)) {
        await session.close();
        return;
      }
      _session = session;
      _authenticatedKey = trusted;
      unawaited(
        session.done.then(
          (_) => _sessionEnded(
            generation,
            const ServerConnectionException(ServerConnectionError.unreachable),
          ),
          onError: (Object error, StackTrace stack) =>
              _sessionEnded(generation, error),
        ),
      );
      await _verifyHostKey(generation, trusted);
      if (!_current(generation) || !identical(_session, session)) return;
      String? operatingSystem;
      try {
        operatingSystem = await session.readOperatingSystem();
      } on Object {
        operatingSystem = null;
      }
      if (!_current(generation) || !identical(_session, session)) return;
      await _verifyHostKey(generation, trusted);
      if (!_current(generation) || !identical(_session, session)) return;
      _currentServer();
      state = ServerConnectionState(
        phase: ServerConnectionPhase.connected,
        operatingSystem: operatingSystem,
      );
      _confirmedHostKey = null;
    } on Object catch (error) {
      await _fail(generation, error);
    }
  }

  Future<void> _verifyHostKey(int generation, ServerHostKey key) async {
    if (!_current(generation)) {
      throw const SshCommandException(SshCommandError.unavailable);
    }
    final pin = await ref
        .read(serversControllerProvider.notifier)
        .readHostKey(_currentServer());
    if (!_current(generation)) {
      throw const SshCommandException(SshCommandError.unavailable);
    }
    _currentServer();
    if (pin == null || !key.matches(pin) || key.type != pin.type) {
      throw const ServerHostKeyMismatchException();
    }
  }

  Future<void> refreshOperatingSystem() async {
    if (!ref.mounted || !state.connected || state.busy) return;
    final generation = _generation;
    final session = _session;
    final key = _authenticatedKey;
    if (session == null || key == null) return;
    try {
      final operatingSystem = await runRemoteOperation<String?>((_, _) async {
        await _verifyHostKey(generation, key);
        String? result;
        try {
          result = await session.readOperatingSystem();
        } on Object {
          result = null;
        }
        await _verifyHostKey(generation, key);
        return result;
      });
      if (!_current(generation) || !identical(_session, session)) return;
      state = ServerConnectionState(
        phase: state.phase,
        operatingSystem: operatingSystem,
      );
    } on Object catch (error) {
      await _fail(generation, error);
    }
  }

  Future<void> _sessionEnded(int generation, Object error) async {
    if (!_current(generation) ||
        state.phase == ServerConnectionPhase.rebooting && _rebootSubmitted) {
      return;
    }
    await _fail(generation, error);
  }

  Future<String?> _readSudoPassword(Server server) async {
    final draft = await ref
        .read(serversControllerProvider.notifier)
        .readConnectionDraft(server);
    return draft.password;
  }

  Future<T> runRemoteOperation<T>(
    Future<T> Function(SshCommandExecutor executor, String? sudoPassword)
    action, {
    bool privileged = false,
    String? sudoPassword,
  }) async {
    if (!ref.mounted || !state.connected || state.remoteOperationBusy) {
      throw const SshCommandException(SshCommandError.unavailable);
    }
    final generation = _generation;
    final session = _session;
    final key = _authenticatedKey;
    if (session is! SshCommandExecutor || key == null) {
      throw const SshCommandException(SshCommandError.unavailable);
    }
    var active = true;
    var commandPending = false;
    var selectedPassword = sudoPassword;
    void guard() {
      if (!active ||
          !_current(generation) ||
          !identical(_session, session) ||
          !state.connected) {
        throw const SshCommandException(SshCommandError.unavailable);
      }
      final current = _currentServer();
      if (!key.endpoint.matches(
        ServerEndpoint(ip: current.ip, port: current.port),
      )) {
        throw const ServerRecordChangedException();
      }
    }

    final executor = _ScopedCommandExecutor((
      command,
      timeout,
      maxOutputBytes,
      stdin,
    ) async {
      guard();
      if (commandPending) throw const SshCommandException(SshCommandError.busy);
      commandPending = true;
      try {
        final pin = await ref
            .read(serversControllerProvider.notifier)
            .readHostKey(_currentServer());
        guard();
        if (pin == null || !key.matches(pin) || key.type != pin.type) {
          throw const ServerHostKeyMismatchException();
        }
        final result = await (session! as SshCommandExecutor).executeCommand(
          command,
          timeout: timeout,
          maxOutputBytes: maxOutputBytes,
          stdin: stdin,
        );
        guard();
        return result;
      } finally {
        commandPending = false;
      }
    });
    state = ServerConnectionState(
      phase: state.phase,
      operatingSystem: state.operatingSystem,
      remoteOperationBusy: true,
    );
    try {
      guard();
      final server = _currentServer();
      if (privileged &&
          selectedPassword == null &&
          server.authMethod == ServerAuthMethod.password) {
        selectedPassword = await _readSudoPassword(server);
        guard();
      }
      if (selectedPassword != null &&
          !ServerSudoPassword.isValid(selectedPassword)) {
        throw const ServerConnectionException(
          ServerConnectionError.invalidSudoPassword,
        );
      }
      final result = await action(
        executor,
        privileged ? selectedPassword : null,
      );
      guard();
      return result;
    } finally {
      active = false;
      selectedPassword = null;
      if (_current(generation) &&
          identical(_session, session) &&
          state.connected) {
        state = ServerConnectionState(
          phase: state.phase,
          operatingSystem: state.operatingSystem,
        );
      }
    }
  }

  Future<void> reboot({String? sudoPassword}) async {
    if (!ref.mounted ||
        !state.connected ||
        state.remoteOperationBusy ||
        _session == null) {
      return;
    }
    final generation = _generation;
    final session = _session!;
    final key = _authenticatedKey;
    if (key == null) return;
    _rebootSubmitted = false;
    var selectedPassword = sudoPassword;
    try {
      final server = _currentServer();
      state = ServerConnectionState(
        phase: ServerConnectionPhase.rebooting,
        operatingSystem: state.operatingSystem,
      );
      if (selectedPassword == null &&
          server.authMethod == ServerAuthMethod.password) {
        selectedPassword = await _readSudoPassword(server);
      }
      if (!_current(generation) || !identical(_session, session)) return;
      _currentServer();
      await _verifyHostKey(generation, key);
      if (!_current(generation) || !identical(_session, session)) return;
      if (selectedPassword != null &&
          !ServerSudoPassword.isValid(selectedPassword)) {
        throw const ServerConnectionException(
          ServerConnectionError.invalidSudoPassword,
        );
      }
      _rebootSubmitted = true;
      final outcome = await session.reboot(sudoPassword: selectedPassword);
      await _finishReboot(generation, outcome);
    } on Object catch (error) {
      if (!_rebootSubmitted ||
          error is ServerRecordChangedException ||
          error is ServerNotFoundException ||
          error is ServerConnectionException &&
              (error.code == ServerConnectionError.rebootRejected ||
                  error.code == ServerConnectionError.rebootUnsupported ||
                  error.code == ServerConnectionError.invalidSudoPassword)) {
        await _fail(generation, error);
      } else {
        await _finishReboot(generation, ServerRebootOutcome.unconfirmed);
      }
    } finally {
      selectedPassword = null;
    }
  }

  Future<void> _finishReboot(
    int generation,
    ServerRebootOutcome outcome,
  ) async {
    if (!_current(generation)) return;
    _generation++;
    state = ServerConnectionState(rebootOutcome: outcome);
    await _closeResources();
  }

  Future<void> _fail(int generation, Object error) async {
    if (!_current(generation)) return;
    _generation++;
    final code = switch (error) {
      ServerConnectionException(:final code) => code,
      ServerRecordChangedException() ||
      ServerNotFoundException() => ServerConnectionError.recordChanged,
      ServerHostKeyMismatchException() => ServerConnectionError.hostKeyMismatch,
      _ => ServerConnectionError.storage,
    };
    final passphraseError =
        code == ServerConnectionError.passphraseRequired ||
        code == ServerConnectionError.invalidPassphrase;
    state = ServerConnectionState(
      phase: passphraseError
          ? ServerConnectionPhase.awaitingPassphrase
          : ServerConnectionPhase.failed,
      error: code == ServerConnectionError.passphraseRequired ? null : code,
    );
    await _closeResources();
  }

  Future<void> disconnect() async {
    if (!ref.mounted) return;
    _generation++;
    _challengeRecord = null;
    _confirmedHostKey = null;
    state = ServerConnectionState(
      rebootOutcome:
          state.phase == ServerConnectionPhase.rebooting && _rebootSubmitted
          ? ServerRebootOutcome.unconfirmed
          : state.rebootOutcome,
    );
    await _closeResources();
  }

  Future<void> _closeResources() async {
    final transport = _transport;
    _transport = null;
    _session = null;
    _authenticatedKey = null;
    final prior = _closing;
    final closing = () async {
      await prior;
      try {
        await transport?.close().timeout(const Duration(seconds: 2));
      } on Object {
        return;
      }
    }();
    _closing = closing;
    await closing;
  }
}

class _ScopedCommandExecutor implements SshCommandExecutor {
  const new(this.dispatch);

  final Future<SshCommandResult> Function(String, Duration, int, Uint8List?)
  dispatch;

  @override
  Future<SshCommandResult> executeCommand(
    String command, {
    required Duration timeout,
    int maxOutputBytes = 65536,
    Uint8List? stdin,
  }) => dispatch(command, timeout, maxOutputBytes, stdin);
}
