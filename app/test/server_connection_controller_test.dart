import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/core/ssh/ssh_command_executor.dart';
import 'package:freely/features/servers/application/server_connection_controller.dart';
import 'package:freely/features/servers/application/server_providers.dart';
import 'package:freely/features/servers/application/servers_controller.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/servers/domain/server_connection_transport.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/domain/server_repository.dart';
import 'package:freely/features/servers/domain/server_sudo_password.dart';

final _server = Server(
  id: 1,
  name: 'Synthetic',
  ip: '192.0.2.1',
  port: 22,
  user: 'operator',
  authMethod: ServerAuthMethod.password,
  createdAt: DateTime.utc(2026, 10),
  updatedAt: DateTime.utc(2026, 10),
);
final ServerConnectionTarget _target = (
  serverId: 1,
  updatedAt: _server.updatedAt,
);
final _key = ServerHostKey(
  endpoint: ServerEndpoint(ip: '192.0.2.1', port: 22),
  type: 'ssh-ed25519',
  fingerprint: 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
);
const _secret = 'synthetic-controller-secret-sentinel';

class _Storage extends Fake implements ServerRepository {
  ServerHostKey? pin = _key;
  List<Server> servers = [_server];
  Completer<void>? trustGate;
  Exception? error;
  int secretReads = 0;
  Completer<void>? credentialGate;
  Completer<void>? pinGate;
  Completer<void>? recordGate;
  int trusts = 0;
  void Function()? onReplace;
  @override
  Future<List<Server>> listServers() async => List.of(servers);
  @override
  Future<ServerHostKey?> readHostKey(ServerEndpoint endpoint) async {
    await pinGate?.future;
    if (error case final Exception failure) throw failure;
    return pin;
  }

  @override
  Future<ServerDraft> readServerDraft(
    int id, {
    DateTime? expectedUpdatedAt,
  }) async {
    secretReads++;
    await credentialGate?.future;
    return const ServerDraft(
      name: 'Synthetic',
      ip: '192.0.2.1',
      port: '22',
      user: 'operator',
      authMethod: ServerAuthMethod.password,
      password: _secret,
    );
  }

  @override
  Future<void> trustHostKey({
    required int serverId,
    required DateTime expectedUpdatedAt,
    required ServerHostKey hostKey,
  }) async {
    trusts++;
    await trustGate?.future;
    if (error case final Exception failure) throw failure;
    pin = hostKey;
  }

  @override
  Future<void> replaceHostKey({
    required int serverId,
    required DateTime expectedUpdatedAt,
    required ServerHostKey expectedHostKey,
    required ServerHostKey hostKey,
  }) async {
    trusts++;
    await trustGate?.future;
    if (pin == null ||
        !pin!.matches(expectedHostKey) ||
        pin!.type != expectedHostKey.type) {
      throw const ServerHostKeyMismatchException();
    }
    pin = hostKey;
    onReplace?.call();
  }

  @override
  Future<Server> updateServer(int id, ServerDraft draft) async {
    await recordGate?.future;
    return _server;
  }

  @override
  Future<void> deleteServer(int id) async {
    await recordGate?.future;
    servers.clear();
  }

  @override
  Future<void> close() async {}
}

class _Session implements ServerConnectionSession, SshCommandExecutor {
  new() {
    completion.future.ignore();
  }
  final completion = Completer<void>();
  int commands = 0;
  Completer<void>? commandGate;
  @override
  Future<SshCommandResult> executeCommand(
    String command, {
    required Duration timeout,
    int maxOutputBytes = 65536,
    Uint8List? stdin,
  }) async {
    commands++;
    await commandGate?.future;
    return const SshCommandResult(exitCode: 0);
  }

  Completer<ServerRebootOutcome>? rebootGate;
  Exception? error;
  int reboots = 0;
  int osReads = 0;
  Completer<String?>? osGate;
  bool osError = false;
  String? operatingSystem = 'Synthetic Linux 1';
  String? receivedSudoPassword;
  int closes = 0;
  @override
  Future<void> get done => completion.future;
  @override
  Future<String?> readOperatingSystem() async {
    osReads++;
    if (osError) throw Exception(_secret);
    return osGate == null ? operatingSystem : await osGate!.future;
  }

  @override
  Future<ServerRebootOutcome> reboot({String? sudoPassword}) async {
    reboots++;
    receivedSudoPassword = sudoPassword;
    if (error case final Exception failure) throw failure;
    return rebootGate == null
        ? ServerRebootOutcome.accepted
        : await rebootGate!.future;
  }

  @override
  Future<void> close() async {
    if (closes > 0) return;
    closes++;
    if (!completion.isCompleted) completion.complete();
  }
}

class _Transport implements ServerConnectionTransport {
  final session = _Session();
  Completer<ServerHostKey>? probeGate;
  Completer<ServerConnectionSession>? authGate;
  int probes = 0;
  int authentications = 0;
  int closes = 0;
  bool connected = false;
  ServerHostKey probeKey = _key;
  ServerConnectionError? authError;
  @override
  Future<ServerHostKey> probe(ServerEndpoint endpoint) async {
    probes++;
    return probeGate == null ? probeKey : await probeGate!.future;
  }

  @override
  Future<ServerConnectionSession> connect({
    required ServerDraft credentials,
    required ServerHostKey trustedHostKey,
    String? passphrase,
  }) async {
    authentications++;
    expect(credentials.password, _secret);
    if (authError case final code?) throw ServerConnectionException(code);
    final result = authGate == null ? session : await authGate!.future;
    connected = true;
    return result;
  }

  @override
  Future<void> close() async {
    if (closes > 0 && !connected) return;
    closes++;
    if (connected) await session.close();
  }
}

Future<ProviderContainer> _container(
  _Storage storage,
  ServerConnectionTransportFactory factory,
) async {
  final container =
      ProviderContainer.test(
          overrides: [
            serverRepositoryFactoryProvider.overrideWithValue(
              () async => storage,
            ),
            serverConnectionTransportFactoryProvider.overrideWithValue(factory),
          ],
        )
        ..listen(serversControllerProvider, (_, next) {})
        ..listen(serverConnectionControllerProvider(_target), (_, next) {});
  await container.read(serversControllerProvider.future);
  return container;
}

void main() {
  for (final change in [
    'cancel',
    'confirm',
    'stalePin',
    'thirdPin',
    'thirdProbe',
    'verifyMismatch',
  ]) {
    test('changed key confirmation is explicit and exact $change', () async {
      final candidate = ServerHostKey(
        endpoint: _key.endpoint,
        type: 'ssh-ed25519',
        fingerprint: 'SHA256:${'B' * 42}A',
      );
      final third = ServerHostKey(
        endpoint: _key.endpoint,
        type: 'ssh-rsa',
        fingerprint: 'SHA256:${'C' * 42}A',
      );
      final storage = _Storage();
      final transports = <_Transport>[];
      final container = await _container(storage, () {
        final transport = _Transport()
          ..probeKey = change == 'thirdProbe' && transports.isNotEmpty
              ? third
              : candidate;
        if (change == 'verifyMismatch') {
          transport.authError = ServerConnectionError.hostKeyMismatch;
        }
        transports.add(transport);
        return transport;
      });
      final provider = serverConnectionControllerProvider(_target);
      final controller = container.read(provider.notifier);
      await controller.connect();
      expect(
        container.read(provider).phase,
        ServerConnectionPhase.awaitingTrust,
      );
      expect(container.read(provider).previousHostKey, _key);
      expect(
        container.read(provider).hostKeyChallenge!.fingerprint,
        candidate.fingerprint,
      );
      expect(storage.secretReads, 0);
      expect(
        transports
            .map((value) => value.authentications)
            .reduce((a, b) => a + b),
        0,
      );
      if (change == 'cancel') {
        await controller.disconnect();
        expect(storage.pin, _key);
        expect(storage.trusts, 0);
      } else {
        if (change == 'stalePin') storage.pin = third;
        if (change == 'thirdPin') storage.onReplace = () => storage.pin = third;
        await controller.trustHostKey();
        if (change == 'confirm') {
          expect(container.read(provider).connected, isTrue);
          expect(storage.pin!.fingerprint, candidate.fingerprint);
          expect(storage.secretReads, 1);
        } else {
          expect(
            container.read(provider).error,
            ServerConnectionError.hostKeyMismatch,
          );
          expect(container.read(provider).phase, ServerConnectionPhase.failed);
          if (change != 'verifyMismatch') {
            expect(storage.secretReads, 0);
          }
        }
      }
      expect(
        transports
            .map((value) => value.authentications)
            .reduce((a, b) => a + b),
        change == 'confirm' || change == 'verifyMismatch' ? 1 : 0,
      );
      expect(
        transports
            .map((value) => value.session.osReads)
            .reduce((a, b) => a + b),
        change == 'confirm' ? 1 : 0,
      );
    });
  }
  test('confirmed key remains exact across passphrase continuation', () async {
    final candidate = ServerHostKey(
      endpoint: _key.endpoint,
      type: 'ssh-ed25519',
      fingerprint: 'SHA256:${'B' * 42}A',
    );
    final third = ServerHostKey(
      endpoint: _key.endpoint,
      type: 'ssh-rsa',
      fingerprint: candidate.fingerprint,
    );
    final storage = _Storage();
    final transports = <_Transport>[];
    final container = await _container(storage, () {
      final transport = _Transport()
        ..probeKey = candidate
        ..authError = ServerConnectionError.passphraseRequired;
      transports.add(transport);
      return transport;
    });
    final provider = serverConnectionControllerProvider(_target);
    final controller = container.read(provider.notifier);
    await controller.connect();
    await controller.trustHostKey();
    expect(
      container.read(provider).phase,
      ServerConnectionPhase.awaitingPassphrase,
    );
    expect(storage.pin!.fingerprint, candidate.fingerprint);
    expect(transports.length, 3);
    expect(transports.map((value) => value.authentications).toList(), [
      0,
      0,
      1,
    ]);
    final reads = storage.secretReads;
    storage.pin = third;
    await controller.submitPassphrase('synthetic-passphrase');
    expect(
      container.read(provider).error,
      ServerConnectionError.hostKeyMismatch,
    );
    expect(container.read(provider).phase, ServerConnectionPhase.failed);
    expect(storage.secretReads, reads);
    expect(transports.length, 3);
    expect(transports.map((value) => value.authentications).toList(), [
      0,
      0,
      1,
    ]);
    expect(transports.every((value) => value.session.osReads == 0), isTrue);
  });
  test(
    'manual OS refresh rereads live session without auth or secrets',
    () async {
      final storage = _Storage();
      final transport = _Transport();
      final container = await _container(storage, () => transport);
      final provider = serverConnectionControllerProvider(_target);
      final controller = container.read(provider.notifier);
      await controller.connect();
      transport.session.operatingSystem = 'Synthetic Linux 2';
      await controller.refreshOperatingSystem();
      expect(container.read(provider).operatingSystem, 'Synthetic Linux 2');
      expect(transport.session.osReads, 2);
      expect(transport.authentications, 1);
      expect(storage.secretReads, 1);
      transport.session.osError = true;
      await controller.refreshOperatingSystem();
      expect(container.read(provider).connected, isTrue);
      expect(container.read(provider).operatingSystem, isNull);
    },
  );
  test(
    'refresh duplicate and late OS cannot revive disconnected session',
    () async {
      final transport = _Transport();
      final container = await _container(_Storage(), () => transport);
      final provider = serverConnectionControllerProvider(_target);
      final controller = container.read(provider.notifier);
      await controller.connect();
      transport.session.osGate = Completer<String?>();
      final reading = controller.refreshOperatingSystem();
      await container.pump();
      await controller.refreshOperatingSystem();
      expect(transport.session.osReads, 2);
      expect(container.read(provider).busy, isTrue);
      await controller.disconnect();
      transport.session.osGate!.complete('Late Linux');
      await reading;
      expect(container.read(provider).connected, isFalse);
      expect(container.read(provider).operatingSystem, isNull);
    },
  );
  for (final operation in ['refresh', 'reboot']) {
    test('rotated shared pin prevents old-session $operation', () async {
      final storage = _Storage();
      final transport = _Transport();
      final container = await _container(storage, () => transport);
      final provider = serverConnectionControllerProvider(_target);
      final controller = container.read(provider.notifier);
      await controller.connect();
      storage.pin = ServerHostKey(
        endpoint: _key.endpoint,
        type: 'ssh-rsa',
        fingerprint: _key.fingerprint,
      );
      if (operation == 'refresh') {
        await controller.refreshOperatingSystem();
      } else {
        await controller.reboot();
      }
      expect(transport.session.reboots, 0);
      expect(transport.session.osReads, 1);
      expect(transport.session.receivedSudoPassword, isNull);
      expect(
        container.read(provider).error,
        ServerConnectionError.hostKeyMismatch,
      );
    });
  }
  for (final changing in ['saving', 'deleting']) {
    test(
      'pending pin read cannot dispatch while record is $changing',
      () async {
        final storage = _Storage();
        final transport = _Transport();
        final container = await _container(storage, () => transport);
        final controller = container.read(
          serverConnectionControllerProvider(_target).notifier,
        );
        await controller.connect();
        storage
          ..pinGate = Completer<void>()
          ..recordGate = Completer<void>();
        final pending = controller.runRemoteOperation((executor, _) async {
          await executor.executeCommand(
            'synthetic-command',
            timeout: const Duration(seconds: 1),
          );
        });
        final failure = expectLater(pending, throwsA(isA<Object>()));
        await container.pump();
        final records = container.read(serversControllerProvider.notifier);
        final Future<Object?> mutation = changing == 'saving'
            ? records.updateServer(
                1,
                const ServerDraft(
                  name: 'Synthetic',
                  ip: '192.0.2.1',
                  port: '22',
                  user: 'operator',
                  authMethod: ServerAuthMethod.password,
                  password: _secret,
                ),
              )
            : records.deleteServer(1);
        await container.pump();
        storage.pinGate!.complete();
        await failure;
        expect(transport.session.commands, 0);
        expect(transport.session.closes, 1);
        storage.recordGate!.complete();
        await mutation;
      },
    );
  }

  test(
    'invalid remote sudo override rejects callback without secret read',
    () async {
      final storage = _Storage();
      final transport = _Transport();
      final container = await _container(storage, () => transport);
      final provider = serverConnectionControllerProvider(_target);
      final controller = container.read(provider.notifier);
      await controller.connect();
      var invoked = false;
      await expectLater(
        controller.runRemoteOperation(
          (_, _) async {
            invoked = true;
          },
          privileged: true,
          sudoPassword: 'invalid\npassword',
        ),
        throwsA(isA<ServerConnectionException>()),
      );
      expect(invoked, isFalse);
      expect(storage.secretReads, 1);
      expect(transport.session.commands, 0);
      expect(container.read(provider).connected, isTrue);
      expect(container.read(provider).remoteOperationBusy, isFalse);
    },
  );

  test(
    'scoped executor is revoked and callbacks release mutual exclusion',
    () async {
      final transport = _Transport();
      final storage = _Storage();
      final container = await _container(storage, () => transport);
      final provider = serverConnectionControllerProvider(_target);
      final controller = container.read(provider.notifier);
      await controller.connect();
      SshCommandExecutor? captured;
      final callbackGate = Completer<void>();
      final pending = controller.runRemoteOperation((executor, password) async {
        captured = executor;
        expect(password, isNull);
        await callbackGate.future;
        await executor.executeCommand(
          'synthetic-read',
          timeout: const Duration(seconds: 1),
        );
      });
      expect(container.read(provider).remoteOperationBusy, isTrue);
      await controller.reboot();
      await expectLater(
        controller.runRemoteOperation((_, _) async {}),
        throwsA(isA<SshCommandException>()),
      );
      expect(transport.session.reboots, 0);
      callbackGate.complete();
      await pending;
      expect(storage.secretReads, 1);
      expect(transport.session.commands, 1);
      expect(container.read(provider).remoteOperationBusy, isFalse);
      await expectLater(
        captured!.executeCommand('late', timeout: const Duration(seconds: 1)),
        throwsA(isA<SshCommandException>()),
      );
      expect(transport.session.commands, 1);
    },
  );

  for (final change in ['missing', 'type', 'fingerprint', 'endpoint']) {
    test('every dispatch rejects changed authenticated pin: $change', () async {
      final storage = _Storage();
      final transport = _Transport();
      final container = await _container(storage, () => transport);
      final controller = container.read(
        serverConnectionControllerProvider(_target).notifier,
      );
      await controller.connect();
      await expectLater(
        controller.runRemoteOperation((executor, _) async {
          await executor.executeCommand(
            'first',
            timeout: const Duration(seconds: 1),
          );
          storage.pin = change == 'missing'
              ? null
              : ServerHostKey(
                  endpoint: ServerEndpoint(
                    ip: change == 'endpoint' ? '192.0.2.2' : _server.ip,
                    port: 22,
                  ),
                  type: change == 'type' ? 'ssh-rsa' : _key.type,
                  fingerprint: change == 'fingerprint'
                      ? 'SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBA'
                      : _key.fingerprint,
                );
          await executor.executeCommand(
            'second',
            timeout: const Duration(seconds: 1),
          );
        }),
        throwsA(isA<ServerHostKeyMismatchException>()),
      );
      expect(transport.session.commands, 1);
      expect(storage.secretReads, 1);
    });
  }

  for (final waiting in ['pin', 'password', 'command']) {
    for (final ending in ['disconnect', 'dispose', 'revision']) {
      test('remote $waiting await cannot dispatch after $ending', () async {
        final storage = _Storage();
        final transport = _Transport();
        final container = await _container(storage, () => transport);
        final controller = container.read(
          serverConnectionControllerProvider(_target).notifier,
        );
        await controller.connect();
        final gate = Completer<void>();
        if (waiting == 'pin') storage.pinGate = gate;
        if (waiting == 'password') storage.credentialGate = gate;
        if (waiting == 'command') transport.session.commandGate = gate;
        final pending = controller.runRemoteOperation((executor, _) async {
          await executor.executeCommand(
            'first',
            timeout: const Duration(seconds: 1),
          );
          await executor.executeCommand(
            'second',
            timeout: const Duration(seconds: 1),
          );
        }, privileged: waiting == 'password');
        final failure = expectLater(pending, throwsA(isA<Object>()));
        await container.pump();
        if (ending == 'disconnect') await controller.disconnect();
        if (ending == 'dispose') container.dispose();
        if (ending == 'revision') {
          storage.servers.clear();
          await container.read(serversControllerProvider.notifier).retry();
        }
        gate.complete();
        await failure;
        expect(transport.session.commands, waiting == 'command' ? 1 : 0);
      });
    }
  }

  test(
    'confirmed remote action selects transient override or saved secret',
    () async {
      for (final override in [null, 'synthetic-override']) {
        final storage = _Storage();
        final transport = _Transport();
        final container = await _container(storage, () => transport);
        final provider = serverConnectionControllerProvider(_target);
        final controller = container.read(provider.notifier);
        await controller.connect();
        await controller.runRemoteOperation(
          (executor, password) async {
            expect(password, override ?? _secret);
            await executor.executeCommand(
              'synthetic-mutation',
              timeout: const Duration(seconds: 1),
            );
          },
          privileged: true,
          sudoPassword: override,
        );
        expect(storage.secretReads, override == null ? 2 : 1);
        expect(container.read(provider).toString(), isNot(contains(_secret)));
        expect(container.read(provider).remoteOperationBusy, isFalse);
      }
    },
  );

  for (final password in [
    'invalid\npassword',
    'invalid\rpassword',
    'invalid\u0000password',
    'x' * (ServerSudoPassword.maxBytes + 1),
    '${'ю' * (ServerSudoPassword.maxBytes ~/ 2)}x',
  ]) {
    test(
      'invalid sudo input refuses command length ${password.length}',
      () async {
        final storage = _Storage();
        final transport = _Transport();
        final container = await _container(storage, () => transport);
        final provider = serverConnectionControllerProvider(_target);
        final controller = container.read(provider.notifier);
        await controller.connect();
        await controller.reboot(sudoPassword: password);
        expect(
          container.read(provider).error,
          ServerConnectionError.invalidSudoPassword,
        );
        expect(transport.session.reboots, 0);
        expect(transport.session.receivedSudoPassword, isNull);
        expect(storage.secretReads, 1);
      },
    );
  }

  for (final password in [
    'x' * ServerSudoPassword.maxBytes,
    'ю' * (ServerSudoPassword.maxBytes ~/ 2),
  ]) {
    test('sudo UTF8 boundary reaches session ${password.length}', () async {
      final transport = _Transport();
      final container = await _container(_Storage(), () => transport);
      final provider = serverConnectionControllerProvider(_target);
      final controller = container.read(provider.notifier);
      await controller.connect();
      await controller.reboot(sudoPassword: password);
      expect(transport.session.reboots, 1);
      expect(transport.session.receivedSudoPassword, password);
      expect(
        container.read(provider).rebootOutcome,
        ServerRebootOutcome.accepted,
      );
    });
  }

  test(
    'OS is read once and failures keep authenticated connection usable',
    () async {
      for (final failing in [false, true]) {
        final transport = _Transport();
        transport.session.osError = failing;
        final container = await _container(_Storage(), () => transport);
        final provider = serverConnectionControllerProvider(_target);
        await container.read(provider.notifier).connect();
        await container.read(provider.notifier).connect();
        expect(container.read(provider).connected, isTrue);
        expect(
          container.read(provider).operatingSystem,
          failing ? null : 'Synthetic Linux 1',
        );
        expect(transport.session.osReads, 1);
        await container.read(provider.notifier).disconnect();
        expect(container.read(provider).operatingSystem, isNull);
      }
    },
  );
  for (final ending in ['done', 'disconnect', 'dispose', 'revision']) {
    test('late OS never publishes connected after $ending', () async {
      final storage = _Storage();
      final transport = _Transport();
      transport.session.osGate = Completer<String?>();
      final container = await _container(storage, () => transport);
      final provider = serverConnectionControllerProvider(_target);
      final pending = container.read(provider.notifier).connect();
      await container.pump();
      await Future<void>.delayed(Duration.zero);
      expect(transport.session.osReads, 1);
      expect(container.read(provider).connected, isFalse);
      if (ending == 'done') transport.session.completion.complete();
      if (ending == 'disconnect') {
        await container.read(provider.notifier).disconnect();
      }
      if (ending == 'dispose') container.dispose();
      if (ending == 'revision') {
        storage.servers.clear();
        await container.read(serversControllerProvider.notifier).retry();
      }
      await Future<void>.delayed(Duration.zero);
      transport.session.osGate!.complete('Late OS');
      await pending;
      if (ending != 'dispose') {
        expect(container.read(provider).connected, isFalse);
      }
      expect(transport.session.reboots, 0);
      expect(transport.session.closes, 1);
    });
  }
  test('saved sudo password is reread after confirmation '
      'and explicit override avoids read', () async {
    for (final override in [null, 'different-synthetic-sudo']) {
      final storage = _Storage();
      final transport = _Transport();
      final container = await _container(storage, () => transport);
      final provider = serverConnectionControllerProvider(_target);
      final controller = container.read(provider.notifier);
      await controller.connect();
      expect(storage.secretReads, 1);
      await controller.reboot(sudoPassword: override);
      expect(storage.secretReads, override == null ? 2 : 1);
      expect(transport.session.receivedSudoPassword, override ?? _secret);
      expect(container.read(provider).toString(), isNot(contains(_secret)));
    }
  });
  for (final ending in ['disconnect', 'done', 'dispose', 'revision']) {
    test(
      'credential reread after $ending cannot send command or revive session',
      () async {
        final storage = _Storage();
        final transport = _Transport();
        final container = await _container(storage, () => transport);
        final provider = serverConnectionControllerProvider(_target);
        final controller = container.read(provider.notifier);
        await controller.connect();
        storage.credentialGate = Completer<void>();
        final pending = controller.reboot();
        await container.pump();
        if (ending == 'disconnect') await controller.disconnect();
        if (ending == 'done') transport.session.completion.complete();
        if (ending == 'dispose') container.dispose();
        if (ending == 'revision') {
          storage.servers.clear();
          await container.read(serversControllerProvider.notifier).retry();
        }
        await Future<void>.delayed(Duration.zero);
        storage.credentialGate!.complete();
        await pending;
        expect(transport.session.reboots, 0);
        expect(transport.session.receivedSudoPassword, isNull);
        if (ending != 'dispose') {
          expect(container.read(provider).connected, isFalse);
        }
      },
    );
  }

  test(
    'provider creation is idle and pin failure never reads credentials',
    () async {
      final storage = _Storage();
      final transport = _Transport();
      final container = await _container(storage, () => transport);
      final provider = serverConnectionControllerProvider(_target);
      expect(container.read(provider).phase, ServerConnectionPhase.idle);
      expect(transport.authentications, 0);
      storage.error = Exception(_secret);
      await container.read(provider.notifier).connect();
      expect(container.read(provider).error, ServerConnectionError.storage);
      expect(storage.secretReads, 0);
      expect(transport.authentications, 0);
      expect(container.read(provider).toString(), isNot(contains(_secret)));
    },
  );

  test(
    'unknown trust waits without secrets and cancel blocks late auth',
    () async {
      final storage = _Storage()..pin = null;
      final attempts = <_Transport>[];
      final container = await _container(storage, () {
        final transport = _Transport();
        attempts.add(transport);
        return transport;
      });
      final provider = serverConnectionControllerProvider(_target);
      final controller = container.read(provider.notifier);
      await controller.connect();
      expect(
        container.read(provider).phase,
        ServerConnectionPhase.awaitingTrust,
      );
      expect(storage.secretReads, 0);
      expect(attempts.single.closes, 1);
      storage.trustGate = Completer<void>();
      final trusting = controller.trustHostKey();
      await Future<void>.delayed(Duration.zero);
      expect(storage.trusts, 1);
      await controller.disconnect();
      storage.trustGate!.complete();
      await trusting;
      expect(storage.trusts, 1);
      expect(storage.secretReads, 0);
      expect(container.read(provider).phase, ServerConnectionPhase.idle);
      expect(attempts.length, 1);
    },
  );

  test(
    'live auth reads OS once without reboot and duplicate connect is ignored',
    () async {
      final transport = _Transport();
      final container = await _container(_Storage(), () => transport);
      final provider = serverConnectionControllerProvider(_target);
      final controller = container.read(provider.notifier);
      await controller.connect();
      await controller.connect();
      await container.pump();
      expect(container.read(provider).connected, isTrue);
      expect(transport.authentications, 1);
      expect(transport.session.reboots, 0);
      await controller.disconnect();
      expect(transport.closes, 2);
      expect(transport.session.closes, 1);
      expect(container.read(provider).connected, isFalse);
    },
  );

  test(
    'duplicate reboot is suppressed and done cannot overwrite accepted outcome',
    () async {
      final transport = _Transport();
      transport.session.rebootGate = Completer<ServerRebootOutcome>();
      final container = await _container(_Storage(), () => transport);
      final provider = serverConnectionControllerProvider(_target);
      final controller = container.read(provider.notifier);
      await controller.reboot();
      expect(transport.session.reboots, 0);
      await controller.connect();
      final pending = controller.reboot();
      await container.pump();
      await controller.reboot();
      transport.session.completion.completeError(
        const ServerConnectionException(ServerConnectionError.unreachable),
      );
      await container.pump();
      expect(container.read(provider).phase, ServerConnectionPhase.rebooting);
      expect(transport.session.reboots, 1);
      transport.session.rebootGate!.complete(ServerRebootOutcome.accepted);
      await pending;
      await container.pump();
      expect(
        container.read(provider).rebootOutcome,
        ServerRebootOutcome.accepted,
      );
      expect(container.read(provider).error, isNull);
      expect(transport.closes, 2);
      expect(transport.session.closes, 1);
    },
  );

  for (final code in [
    ServerConnectionError.rebootRejected,
    ServerConnectionError.rebootUnsupported,
  ]) {
    test('reboot rejection preserves safe category ${code.name}', () async {
      final transport = _Transport();
      transport.session.error = ServerConnectionException(code);
      final container = await _container(_Storage(), () => transport);
      final provider = serverConnectionControllerProvider(_target);
      final controller = container.read(provider.notifier);
      await controller.connect();
      await controller.reboot();
      await container.pump();
      expect(container.read(provider).error, code);
      expect(container.read(provider).connected, isFalse);
      expect(transport.authentications, 1);
      expect(transport.session.reboots, 1);
      expect(transport.closes, 2);
    });
  }

  test(
    'unexpected remote failure becomes unconfirmed without secret or retry',
    () async {
      final transport = _Transport();
      transport.session.error = Exception(_secret);
      final container = await _container(_Storage(), () => transport);
      final provider = serverConnectionControllerProvider(_target);
      final controller = container.read(provider.notifier);
      await controller.connect();
      await controller.reboot();
      expect(
        container.read(provider).rebootOutcome,
        ServerRebootOutcome.unconfirmed,
      );
      expect(container.read(provider).error, isNull);
      expect(container.read(provider).toString(), isNot(contains(_secret)));
      expect(transport.authentications, 1);
      expect(transport.session.reboots, 1);
    },
  );

  test(
    'disconnect during reboot ignores late result and never repeats',
    () async {
      final transport = _Transport();
      transport.session.rebootGate = Completer<ServerRebootOutcome>();
      final container = await _container(_Storage(), () => transport);
      final provider = serverConnectionControllerProvider(_target);
      final controller = container.read(provider.notifier);
      await controller.connect();
      final pending = controller.reboot();
      await Future<void>.delayed(Duration.zero);
      expect(transport.session.reboots, 1);
      await controller.disconnect();
      transport.session.rebootGate!.complete(ServerRebootOutcome.accepted);
      await pending;
      expect(
        container.read(provider).rebootOutcome,
        ServerRebootOutcome.unconfirmed,
      );
      expect(container.read(provider).connected, isFalse);
      expect(transport.session.reboots, 1);
      expect(transport.closes, 2);
    },
  );

  test(
    'done failure stops session and only manual retry creates another',
    () async {
      final attempts = <_Transport>[];
      final container = await _container(_Storage(), () {
        final t = _Transport();
        attempts.add(t);
        return t;
      });
      final provider = serverConnectionControllerProvider(_target);
      final controller = container.read(provider.notifier);
      await controller.connect();
      attempts.last.session.completion.completeError(
        const ServerConnectionException(ServerConnectionError.timeout),
      );
      await container.pump();
      expect(container.read(provider).error, ServerConnectionError.timeout);
      expect(container.read(provider).connected, isFalse);
      expect(attempts.length, 2);
      await controller.connect();
      expect(attempts.length, 4);
      expect(container.read(provider).connected, isTrue);
      await controller.disconnect();
    },
  );

  test(
    'record removal stops session and refuses reboot without command',
    () async {
      final storage = _Storage();
      final transport = _Transport();
      final container = await _container(storage, () => transport);
      final provider = serverConnectionControllerProvider(_target);
      final controller = container.read(provider.notifier);
      await controller.connect();
      storage.servers.clear();
      await container.read(serversControllerProvider.notifier).retry();
      await controller.reboot();
      expect(transport.session.reboots, 0);
      expect(transport.closes, 2);
      expect(container.read(provider).connected, isFalse);
    },
  );

  test('dispose closes late authenticated session without reboot', () async {
    final transport = _Transport()
      ..authGate = Completer<ServerConnectionSession>();
    final container = await _container(_Storage(), () => transport);
    final controller = container.read(
      serverConnectionControllerProvider(_target).notifier,
    );
    final connecting = controller.connect();
    await Future<void>.delayed(Duration.zero);
    container.dispose();
    transport.authGate!.complete(transport.session);
    await connecting;
    expect(transport.closes, 1);
    expect(transport.session.closes, 1);
    expect(transport.session.reboots, 0);
  });
}
