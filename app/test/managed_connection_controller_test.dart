import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/core/ssh/ssh_command_executor.dart';
import 'package:freely/features/servers/application/server_connection_controller.dart';
import 'package:freely/features/servers/application/server_state.dart';
import 'package:freely/features/servers/application/servers_controller.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/xray/application/xray_controller.dart';
import 'package:freely/features/xray/domain/xray_runtime.dart';
import 'package:freely/features/xray_connections/application/managed_connections_controller.dart';
import 'package:freely/features/xray_connections/domain/managed_connection.dart';
import 'package:freely/features/xray_connections/protocols/vless_reality/vless_reality_handler.dart';

final _revision = DateTime.utc(2026);
final _server = Server(
  id: 1,
  name: 'Synthetic',
  ip: '192.0.2.2',
  port: 22,
  user: 'root',
  authMethod: ServerAuthMethod.ssh,
  createdAt: _revision,
  updatedAt: _revision,
);
final ({int serverId, DateTime updatedAt}) _target = (
  serverId: 1,
  updatedAt: _revision,
);

class _Servers extends ServersController {
  Completer<void>? pinGate;
  final pinStarted = Completer<void>();
  @override
  Future<ServersState> build() async => ServersState(servers: [_server]);
  @override
  Future<ServerHostKey?> readHostKey(Server expected) async {
    if (!pinStarted.isCompleted) pinStarted.complete();
    await pinGate?.future;
    return ServerHostKey(
      endpoint: ServerEndpoint(ip: expected.ip, port: expected.port),
      type: 'ssh-ed25519',
      fingerprint: 'SHA256:${'A' * 43}',
    );
  }
}

class _Executor implements SshCommandExecutor {
  @override
  Future<SshCommandResult> executeCommand(
    String command, {
    required Duration timeout,
    int maxOutputBytes = 65536,
    Uint8List? stdin,
  }) async => const SshCommandResult(
    exitCode: 0,
    stdout: 'LISTEN 0 128 0.0.0.0:443 0.0.0.0:* users:(("xray",pid=8,fd=3))',
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _InspectionRuntime implements XrayRuntime {
  final privileges = <bool>[];
  final passwords = <String?>[];
  XrayRuntimeException? failure;
  @override
  Future<XrayRuntimeSnapshot> inspect({
    bool privileged = false,
    String? sudoPassword,
  }) async {
    privileges.add(privileged);
    passwords.add(sudoPassword);
    final error = failure;
    if (error != null) throw error;
    if (!privileged) {
      throw const XrayRuntimeException(XrayRuntimeError.permissionDenied);
    }
    return const XrayRuntimeSnapshot(
      config: {'inbounds': <Object?>[]},
      digest: 'stable',
      serviceIdentity: 'service',
      active: true,
      mainPid: 8,
    );
  }

  @override
  XrayRuntimeCandidate merge(
    XrayRuntimeSnapshot snapshot,
    XrayInboundArtifact artifact,
  ) => XrayRuntimeCandidate(
    json: '{}',
    ownedTag: artifact.tag,
    alreadyPresent: true,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Connection extends ServerConnectionController {
  new() : super(_target);
  int commands = 0;
  bool executeAction = false;
  bool? lastPrivileged;
  String? cachedPassword;
  bool initiallyBusy = false;
  bool initiallyConnected = true;
  @override
  ServerConnectionState build() {
    ref.watch(serversControllerProvider);
    return ServerConnectionState(
      phase: initiallyConnected
          ? ServerConnectionPhase.connected
          : ServerConnectionPhase.idle,
      remoteOperationBusy: initiallyBusy,
    );
  }

  @override
  Future<T> runRemoteOperation<T>(
    Future<T> Function(SshCommandExecutor, String?) action, {
    bool privileged = false,
    String? sudoPassword,
  }) async {
    commands++;
    lastPrivileged = privileged;
    if (executeAction) {
      return await action(_Executor(), privileged ? cachedPassword : null);
    }
    throw const SshCommandException(SshCommandError.unavailable);
  }

  void disconnectForTest() {
    state = const ServerConnectionState();
  }

  void reconnectForTest() {
    state = const ServerConnectionState(phase: ServerConnectionPhase.connected);
  }
}

class _Xray extends XrayController {
  new() : super(_target);
  @override
  XrayState build() =>
      const XrayState(presence: XrayPresence.installed, version: 'v26.3.27');
}

class _Repository implements ManagedConnectionRepository {
  final started = Completer<void>();
  Completer<void>? listGate;
  bool closed = false;
  bool failList = false;
  List<ManagedXrayConnection> records = [];
  List<Map<String, String>> users = [];
  int payloadVersion = 3;
  @override
  Future<List<ManagedXrayConnection>> list(int serverId) async {
    if (!started.isCompleted) started.complete();
    await listGate?.future;
    if (closed || failList) throw StateError('closed');
    return records;
  }

  @override
  Future<void> close() async {
    closed = true;
  }

  @override
  Future<ConnectionIntent> read(String id) async {
    final record = records.singleWhere((r) => r.id == id);
    return ConnectionIntent(
      connection: record,
      payloadVersion: payloadVersion,
      payload: jsonEncode({
        'port': record.port,
        'uuid': '11111111-1111-4111-8111-111111111111',
        'privateKey': 'A' * 43,
        'publicKey': 'B' * 43,
        'shortId': 'abcdef0123456789',
        'targetAddress': '1.1.1.1',
        'serverName': 'www.microsoft.com',
        'listen': '0.0.0.0',
        'targetHostname': 'www.microsoft.com',
        'users': users,
      }),
      serverRevision: _revision,
      serverIdentity: '192.0.2.2:22:ssh-ed25519:SHA256:${'A' * 43}',
    );
  }

  @override
  Future<void> saveIntent(ConnectionIntent intent) async =>
      throw UnimplementedError();
  @override
  Future<void> setStatus(String id, ManagedConnectionStatus status) async {
    records = records
        .map((record) => record.id == id ? record.withStatus(status) : record)
        .toList(growable: false);
  }

  @override
  Future<ConnectionPendingOperation?> pending(String id) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ProviderContainer _container(
  _Repository repository,
  _Servers servers,
  _Connection connection, {
  _InspectionRuntime? runtime,
}) => ProviderContainer(
  overrides: [
    if (runtime != null)
      xrayRuntimeFactoryProvider.overrideWithValue((_) => runtime),
    serversControllerProvider.overrideWith(() => servers),
    serverConnectionControllerProvider(_target).overrideWith(() => connection),
    xrayControllerProvider(_target).overrideWith(_Xray.new),
    managedConnectionRepositoryProvider.overrideWith((ref) async {
      ref.onDispose(() => unawaited(repository.close()));
      return repository;
    }),
  ],
);
void main() {
  for (final operation in ['create', 'update']) {
    for (final scenario in [
      (
        failure: const XrayRuntimeException(XrayRuntimeError.unsupportedLayout),
        expected: ManagedConnectionError.unsupportedLayout,
      ),
      (
        failure: const XrayRuntimeException(
          XrayRuntimeError.unsupportedLayout,
          commandSubmitted: true,
        ),
        expected: ManagedConnectionError.unconfirmed,
      ),
      (
        failure: const XrayRuntimeException(XrayRuntimeError.permissionDenied),
        expected: ManagedConnectionError.sudoRequired,
      ),
      (
        failure: const XrayRuntimeException(
          XrayRuntimeError.unsupportedVersion,
        ),
        expected: ManagedConnectionError.runtimeUnavailable,
      ),
    ]) {
      test(
        '$operation preserves runtime error ${scenario.expected.name}',
        () async {
          final repository = _Repository();
          if (operation == 'update') {
            repository.records = [
              ManagedXrayConnection(
                id: 'saved',
                serverId: 1,
                name: 'Saved inbound',
                typeId: 'vless-reality',
                port: 443,
                createdAt: _revision,
                updatedAt: _revision,
              ),
            ];
          }
          final runtime = _InspectionRuntime();
          final container = _container(
            repository,
            _Servers(),
            _Connection()..executeAction = true,
            runtime: runtime,
          );
          await container.read(serversControllerProvider.future);
          final subscription = container.listen(
            managedConnectionsControllerProvider(_target),
            (_, _) {},
          );
          await repository.started.future;
          await container.pump();
          runtime.failure = scenario.failure;
          final controller = container.read(
            managedConnectionsControllerProvider(_target).notifier,
          );
          final result = operation == 'create'
              ? await controller.create(
                  'Name',
                  'vless-reality',
                  const VlessRealityDraft(),
                )
              : await controller.update(
                  'saved',
                  'Name',
                  const VlessRealityDraft(),
                );
          expect(result, isFalse);
          expect(
            container.read(managedConnectionsControllerProvider(_target)).error,
            scenario.expected,
          );
          subscription.close();
          container.dispose();
        },
      );
    }
  }

  test('refresh and export reuse privileged cached sudo', () async {
    final repository = _Repository()
      ..records = [
        ManagedXrayConnection(
          id: 'protected',
          serverId: 1,
          name: 'Protected',
          typeId: 'vless-reality',
          port: 443,
          createdAt: _revision,
          updatedAt: _revision,
        ),
      ]
      ..users = [
        {
          'id': 'a' * 32,
          'name': 'Alice',
          'uuid': '22222222-2222-4222-8222-222222222222',
        },
      ];
    final connection = _Connection()
      ..executeAction = true
      ..cachedPassword = 'synthetic-sudo';
    final runtime = _InspectionRuntime();
    final container = _container(
      repository,
      _Servers(),
      connection,
      runtime: runtime,
    );
    await container.read(serversControllerProvider.future);
    final subscription = container.listen(
      managedConnectionsControllerProvider(_target),
      (_, _) {},
    );
    await repository.started.future;
    await container.pump();
    expect(
      container
          .read(managedConnectionsControllerProvider(_target))
          .records
          .single
          .status,
      ManagedConnectionStatus.configured,
    );
    expect(connection.lastPrivileged, isTrue);
    expect(runtime.privileges, [true, true]);
    expect(runtime.passwords, ['synthetic-sudo', 'synthetic-sudo']);
    final controller = container.read(
      managedConnectionsControllerProvider(_target).notifier,
    );
    final link = await controller.exportUser('protected', 'a' * 32);
    expect(link, isNotNull);
    expect(runtime.privileges, [true, true, true]);
    expect(runtime.passwords.last, 'synthetic-sudo');
    expect(connection.lastPrivileged, isTrue);
    subscription.close();
    container.dispose();
  });

  test(
    'offline unknown payload retains saved inbound without exposing users',
    () async {
      final repository = _Repository()
        ..payloadVersion = 99
        ..records = [
          ManagedXrayConnection(
            id: 'unsupported-payload',
            serverId: 1,
            name: 'Saved inbound',
            typeId: 'vless-reality',
            port: 443,
            createdAt: _revision,
            updatedAt: _revision,
          ),
        ]
        ..users = [
          {
            'id': 'a' * 32,
            'name': 'Alice',
            'uuid': '22222222-2222-4222-8222-222222222222',
          },
        ];
      final connection = _Connection()..initiallyConnected = false;
      final container = _container(repository, _Servers(), connection);
      final subscription = container.listen(
        managedConnectionsControllerProvider(_target),
        (_, _) {},
      );
      await repository.started.future;
      await container.pump();
      final state = container.read(
        managedConnectionsControllerProvider(_target),
      );
      expect(state.records.single.id, 'unsupported-payload');
      expect(state.records.single.name, 'Saved inbound');
      expect(state.records.single.status, ManagedConnectionStatus.unknown);
      expect(state.users, isEmpty);
      expect(state.refreshError, isNull);
      expect(connection.commands, 0);
      subscription.close();
      container.dispose();
    },
  );

  test('offline safe users metadata contains no credential material', () async {
    final repository = _Repository()
      ..records = [
        ManagedXrayConnection(
          id: 'named',
          serverId: 1,
          name: 'Inbound',
          typeId: 'vless-reality',
          port: 443,
          createdAt: _revision,
          updatedAt: _revision,
        ),
      ]
      ..users = [
        {
          'id': 'a' * 32,
          'name': 'Alice',
          'uuid': '22222222-2222-4222-8222-222222222222',
        },
      ];
    final connection = _Connection()..initiallyConnected = false;
    final container = _container(repository, _Servers(), connection);
    final subscription = container.listen(
      managedConnectionsControllerProvider(_target),
      (_, _) {},
    );
    await repository.started.future;
    await container.pump();
    final state = container.read(managedConnectionsControllerProvider(_target));
    final user = state.users['named']!.single;
    expect(user.id, 'a' * 32);
    expect(user.name, 'Alice');
    expect(user.toString(), isNot(contains('22222222')));
    expect(
      await container
          .read(managedConnectionsControllerProvider(_target).notifier)
          .exportUser('named', user.id),
      isNull,
    );
    expect(connection.commands, 0);
    subscription.close();
    container.dispose();
  });
  test(
    'export refuses busy session and disconnect during pin lookup',
    () async {
      final repository = _Repository();
      final servers = _Servers();
      final connection = _Connection()..initiallyBusy = true;
      final container = _container(repository, servers, connection);
      final subscription = container.listen(
        managedConnectionsControllerProvider(_target),
        (_, _) {},
      );
      await container.read(serversControllerProvider.future);
      await repository.started.future;
      await container.pump();
      final controller = container.read(
        managedConnectionsControllerProvider(_target).notifier,
      );
      expect(await controller.exportUser('named', 'user'), isNull);
      expect(connection.commands, 0);
      connection.reconnectForTest();
      servers.pinGate = Completer<void>();
      final action = controller.exportUser('named', 'user');
      await servers.pinStarted.future;
      connection.disconnectForTest();
      servers.pinGate!.complete();
      expect(await action, isNull);
      expect(connection.commands, 0);
      subscription.close();
      container.dispose();
    },
  );
  test('export rejects connection belonging to another server', () async {
    final repository = _Repository();
    final connection = _Connection()..executeAction = true;
    final container = _container(repository, _Servers(), connection);
    final subscription = container.listen(
      managedConnectionsControllerProvider(_target),
      (_, _) {},
    );
    await container.read(serversControllerProvider.future);
    await repository.started.future;
    await container.pump();
    repository.records = [
      ManagedXrayConnection(
        id: 'foreign',
        serverId: 2,
        name: 'Foreign',
        typeId: 'vless-reality',
        port: 443,
        createdAt: _revision,
        updatedAt: _revision,
      ),
    ];
    expect(
      await container
          .read(managedConnectionsControllerProvider(_target).notifier)
          .exportUser('foreign', 'user'),
      isNull,
    );
    expect(
      container.read(managedConnectionsControllerProvider(_target)).error,
      ManagedConnectionError.conflict,
    );
    expect(connection.commands, 1);
    subscription.close();
    container.dispose();
  });

  test(
    'offline opening keeps canonical metadata and hides unconfirmed creation',
    () async {
      final repository = _Repository()
        ..records = [
          ManagedXrayConnection(
            id: 'created',
            serverId: 1,
            name: 'Created',
            typeId: 'vless-reality',
            port: 443,
            createdAt: _revision,
            updatedAt: _revision,
          ),
          ManagedXrayConnection(
            id: 'pending',
            serverId: 1,
            name: 'Pending',
            typeId: 'vless-reality',
            port: 444,
            createdAt: _revision,
            updatedAt: _revision,
            visible: false,
          ),
        ];
      final connection = _Connection()..initiallyConnected = false;
      final container = _container(repository, _Servers(), connection);
      final subscription = container.listen(
        managedConnectionsControllerProvider(_target),
        (_, _) {},
      );
      await repository.started.future;
      await container.pump();
      final state = container.read(
        managedConnectionsControllerProvider(_target),
      );
      expect(state.records.map((r) => r.id), ['created']);
      expect(state.records.single.status, ManagedConnectionStatus.unknown);
      expect(state.error, isNull);
      expect(connection.commands, 0);
      subscription.close();
      container.dispose();
    },
  );
  test(
    'passive refresh errors are separate from explicit action errors',
    () async {
      final repository = _Repository()..failList = true;
      final container = _container(repository, _Servers(), _Connection());
      final subscription = container.listen(
        managedConnectionsControllerProvider(_target),
        (_, _) {},
      );
      await repository.started.future;
      await container.pump();
      var state = container.read(managedConnectionsControllerProvider(_target));
      expect(state.error, isNull);
      expect(state.refreshError, ManagedConnectionError.storage);
      repository.failList = false;
      await container.read(serversControllerProvider.future);
      expect(
        await container
            .read(managedConnectionsControllerProvider(_target).notifier)
            .create('Name', 'vless-reality', const VlessRealityDraft()),
        isFalse,
      );
      state = container.read(managedConnectionsControllerProvider(_target));
      expect(state.error, ManagedConnectionError.unconfirmed);
      subscription.close();
      container.dispose();
    },
  );

  test(
    'persisted configured status becomes unknown when inspection is busy',
    () async {
      final repository = _Repository()
        ..records = [
          ManagedXrayConnection(
            id: 'id',
            serverId: 1,
            name: 'Endpoint',
            typeId: 'vless-reality',
            port: 443,
            createdAt: _revision,
            updatedAt: _revision,
            status: ManagedConnectionStatus.configured,
          ),
        ];
      final connection = _Connection()..initiallyBusy = true;
      final container = _container(repository, _Servers(), connection);
      final subscription = container.listen(
        managedConnectionsControllerProvider(_target),
        (_, _) {},
      );
      await repository.started.future;
      await container.pump();
      expect(
        container
            .read(managedConnectionsControllerProvider(_target))
            .records
            .single
            .status,
        ManagedConnectionStatus.unknown,
      );
      expect(connection.commands, 0);
      subscription.close();
      container.dispose();
    },
  );

  test(
    'pending operation retains repository then releases disposed owner',
    () async {
      final repository = _Repository()..listGate = Completer<void>();
      final container = _container(repository, _Servers(), _Connection());
      final subscription = container.listen(
        managedConnectionsControllerProvider(_target),
        (_, _) {},
      );
      await repository.started.future;
      subscription.close();
      await container.pump();
      expect(repository.closed, isFalse);
      repository.listGate!.complete();
      await container.pump();
      await container.pump();
      expect(repository.closed, isTrue);
      container.dispose();
    },
  );
  test('pin await disconnect reconnect cancels previous consent', () async {
    final repository = _Repository();
    final servers = _Servers();
    final connection = _Connection();
    final container = _container(repository, servers, connection);
    final subscription = container.listen(
      managedConnectionsControllerProvider(_target),
      (_, _) {},
    );
    await container.read(serversControllerProvider.future);
    await repository.started.future;
    await container.pump();
    servers.pinGate = Completer<void>();
    final action = container
        .read(managedConnectionsControllerProvider(_target).notifier)
        .create('Endpoint', 'vless-reality', const VlessRealityDraft());
    await servers.pinStarted.future;
    connection
      ..disconnectForTest()
      ..reconnectForTest();
    servers.pinGate!.complete();
    expect(await action, isFalse);
    expect(connection.commands, 0);
    subscription.close();
    container.dispose();
  });
}
