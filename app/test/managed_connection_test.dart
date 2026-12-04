import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:freely/core/ssh/ssh_command_executor.dart';
import 'package:freely/features/xray/data/xray_config_document.dart';
import 'package:freely/features/xray/domain/xray_runtime.dart';
import 'package:freely/features/xray_connections/application/managed_connection_service.dart';
import 'package:freely/features/xray_connections/domain/managed_connection.dart';
import 'package:freely/features/xray_connections/protocols/vless_reality/vless_reality_handler.dart';

class _Executor implements SshCommandExecutor {
  final commands = <String>[];
  String socketOutput = '';
  String dnsOutput = '1.1.1.1\nFREELY_SELF\n192.0.2.2\n';
  String tlsOutput =
      'New, TLSv1.3\nALPN protocol: h2\nVerify return code: 0 (ok)';
  int keyCalls = 0;
  @override
  Future<SshCommandResult> executeCommand(
    String command, {
    required Duration timeout,
    int maxOutputBytes = 65536,
    Uint8List? stdin,
  }) async {
    commands.add(command);
    if (command.contains('ss -H -ltn') ||
        command.contains('exec') && command.contains('-ltnp')) {
      return SshCommandResult(exitCode: 0, stdout: socketOutput);
    }
    if (command == VlessRealityHandler.dnsCommand) {
      return SshCommandResult(exitCode: 0, stdout: dnsOutput);
    }
    if (command == VlessRealityHandler.tlsCommand) {
      return SshCommandResult(exitCode: 0, stdout: tlsOutput);
    }
    keyCalls++;
    return SshCommandResult(
      exitCode: 0,
      stdout:
          'PrivateKey: ${'A' * 43}\n'
          'Password (PublicKey): ${'B' * 43}\nHash32: ${'C' * 43}\n',
    );
  }
}

class _Repository implements ManagedConnectionRepository {
  final intents = <String, ConnectionIntent>{};
  bool failStatus = false;
  bool failCommit = false;
  void Function(ConnectionPendingOperation)? afterBegin;
  final operations = <String, ConnectionPendingOperation>{};
  @override
  Future<void> close() async {}
  @override
  Future<List<ManagedXrayConnection>> list(int id) async => intents.values
      .where((c) => c.connection.serverId == id)
      .map((c) => c.connection)
      .toList();
  @override
  Future<ConnectionIntent> read(String id) async => intents[id]!;
  @override
  Future<void> saveIntent(ConnectionIntent intent) async {
    intents[intent.connection.id] = intent;
  }

  @override
  Future<void> setStatus(String id, ManagedConnectionStatus status) async {
    if (failStatus) {
      throw const ManagedConnectionException(ManagedConnectionError.storage);
    }
    final old = intents[id]!;
    intents[id] = ConnectionIntent(
      connection: old.connection.withStatus(status),
      payloadVersion: old.payloadVersion,
      payload: old.payload,
      serverRevision: old.serverRevision,
      serverIdentity: old.serverIdentity,
    );
  }

  @override
  Future<void> setVisible(String id, {required bool visible}) async {
    final old = intents[id]!;
    intents[id] = ConnectionIntent(
      connection: old.connection.withVisible(visible: visible),
      payloadVersion: old.payloadVersion,
      payload: old.payload,
      serverRevision: old.serverRevision,
      serverIdentity: old.serverIdentity,
    );
  }

  @override
  Future<ConnectionPendingOperation?> pending(String id) async =>
      operations[id];
  @override
  Future<void> beginOperation(ConnectionPendingOperation operation) async {
    if (operations.containsKey(operation.original.connection.id)) {
      throw const ManagedConnectionException(ManagedConnectionError.conflict);
    }
    operations[operation.original.connection.id] = operation;
    afterBegin?.call(operation);
  }

  @override
  Future<void> commitOperation(
    String operationId, {
    required DateTime serverRevision,
    required String serverIdentity,
  }) async {
    if (failCommit) {
      throw const ManagedConnectionException(ManagedConnectionError.storage);
    }
    final operation = operations.values.singleWhere(
      (o) => o.operationId == operationId,
    );
    if (operation.candidate case final candidate?) {
      intents[operation.original.connection.id] = ConnectionIntent(
        connection: candidate.connection
            .withStatus(ManagedConnectionStatus.configured)
            .withVisible(visible: true),
        payloadVersion: candidate.payloadVersion,
        payload: candidate.payload,
        serverRevision: serverRevision,
        serverIdentity: serverIdentity,
      );
    } else {
      intents.remove(operation.original.connection.id);
    }
    operations.remove(operation.original.connection.id);
  }

  @override
  Future<void> rejectOperation(
    String operationId, {
    required DateTime serverRevision,
    required String serverIdentity,
  }) async {
    operations.removeWhere(
      (id, operation) => operation.operationId == operationId,
    );
  }
}

class _Runtime implements XrayRuntime {
  new(this.repository);
  final _Repository repository;
  Map<String, Object?> config = {'inbounds': <Object?>[]};
  int applyCount = 0;
  int inspectCount = 0;
  bool requirePrivilegedInspect = false;
  String? expectedSudoPassword;
  bool active = true;
  String digest = 'digest';
  bool unconfirmed = false;
  bool rejectValidation = false;
  XrayRuntimeApplyStatus receiptStatus = XrayRuntimeApplyStatus.unconfirmed;
  final operationIds = <String>[];
  bool loseResponse = false;
  @override
  Future<XrayRuntimeSnapshot> inspect({
    bool privileged = false,
    String? sudoPassword,
  }) async {
    inspectCount++;
    if (requirePrivilegedInspect &&
        (!privileged || sudoPassword != expectedSudoPassword)) {
      throw const XrayRuntimeException(XrayRuntimeError.permissionDenied);
    }
    return XrayRuntimeSnapshot(
      config: config,
      digest: digest,
      serviceIdentity: 'service',
      active: active,
      mainPid: 8,
    );
  }

  @override
  XrayRuntimeCandidate merge(
    XrayRuntimeSnapshot snapshot,
    XrayInboundArtifact artifact,
  ) {
    final inbounds = snapshot.config['inbounds']! as List<Object?>;
    final matches = inbounds.whereType<Map<String, Object?>>().where(
      (c) => c['tag'] == artifact.tag,
    );
    if (matches.isNotEmpty &&
        jsonEncode(matches.single) != jsonEncode(artifact.inbound)) {
      throw const XrayRuntimeException(XrayRuntimeError.configurationConflict);
    }
    return XrayRuntimeCandidate(
      json: jsonEncode({
        'inbounds': [...inbounds, if (matches.isEmpty) artifact.inbound],
      }),
      ownedTag: artifact.tag,
      alreadyPresent: matches.isNotEmpty,
    );
  }

  @override
  XrayRuntimeCandidate replace(
    XrayRuntimeSnapshot snapshot, {
    required XrayInboundArtifact expected,
    required XrayInboundArtifact replacement,
  }) => XrayConfigDocument.replace(
    snapshot,
    expected: expected,
    replacement: replacement,
  );
  @override
  XrayRuntimeCandidate remove(
    XrayRuntimeSnapshot snapshot, {
    required XrayInboundArtifact expected,
  }) => XrayConfigDocument.remove(snapshot, expected: expected);
  @override
  Future<XrayRuntimeApplyResult> apply(
    XrayRuntimeSnapshot snapshot,
    XrayRuntimeCandidate candidate, {
    required String operationId,
    required Future<bool> Function() verifyReadiness,
    String? sudoPassword,
  }) async {
    expect(
      repository.intents.containsKey(operationId) ||
          repository.operations.values.any((o) => o.operationId == operationId),
      isTrue,
      reason: 'Durable intent before remote submission',
    );
    applyCount++;
    operationIds.add(operationId);
    if (rejectValidation) {
      throw const XrayRuntimeException(
        XrayRuntimeError.validationFailed,
        commandSubmitted: true,
      );
    }
    final original = config;
    config = jsonDecode(candidate.json) as Map<String, Object?>;
    if (unconfirmed) {
      return const XrayRuntimeApplyResult(XrayRuntimeApplyStatus.unconfirmed);
    }
    final ready = await verifyReadiness();
    receiptStatus = ready
        ? XrayRuntimeApplyStatus.applied
        : XrayRuntimeApplyStatus.recovered;
    if (!ready) config = original;
    if (loseResponse) {
      throw const XrayRuntimeException(
        XrayRuntimeError.commandFailed,
        commandSubmitted: true,
      );
    }
    return XrayRuntimeApplyResult(
      candidate.alreadyPresent && ready
          ? XrayRuntimeApplyStatus.alreadyPresent
          : receiptStatus,
      snapshot: await inspect(),
    );
  }

  @override
  Future<XrayRuntimeApplyResult> reconcile(
    String operationId, {
    bool privileged = false,
    String? sudoPassword,
  }) async => XrayRuntimeApplyResult(receiptStatus, snapshot: await inspect());
}

class _Draft extends ConnectionDraft {
  const new([this.port = 8443]);
  final int port;
}

class _OtherHandler implements ConnectionTypeHandler {
  int preparations = 0;
  void Function()? onReady;
  bool isReady = true;
  @override
  ConnectionTypeDescriptor get descriptor =>
      const ConnectionTypeDescriptor(id: 'test-only', label: 'Test');
  @override
  Future<PreparedConnection> prepare(
    ConnectionDraft draft, {
    required String tag,
    required SshCommandExecutor executor,
    required String serverAddress,
    String? sudoPassword,
  }) async {
    preparations++;
    return decode(1, 'restricted', tag: tag);
  }

  @override
  PreparedConnection decode(
    int version,
    String payload, {
    required String tag,
  }) => PreparedConnection(
    port: payload.startsWith('updated:')
        ? int.parse(payload.substring(8))
        : 8443,
    payloadVersion: 1,
    payload: payload,
    inbound: {
      'tag': tag,
      'port': payload.startsWith('updated:')
          ? int.parse(payload.substring(8))
          : 8443,
      'protocol': 'test-only',
    },
  );
  @override
  Future<bool> ready(
    SshCommandExecutor executor,
    PreparedConnection prepared, {
    required int mainPid,
    bool privileged = false,
    String? sudoPassword,
  }) async {
    onReady?.call();
    return isReady;
  }

  @override
  ConnectionDraft editDraft(PreparedConnection previous) =>
      _Draft(previous.port);
  @override
  Future<PreparedConnection> prepareEdit(
    ConnectionDraft draft, {
    required PreparedConnection previous,
    required String tag,
    required SshCommandExecutor executor,
    required String serverAddress,
    required int mainPid,
    String? sudoPassword,
  }) async => (draft as _Draft).port == previous.port
      ? previous
      : decode(1, 'updated:${draft.port}', tag: tag);
}

Future<
  ({
    ManagedConnectionService service,
    _Repository repository,
    _Runtime runtime,
    _OtherHandler handler,
    ManagedXrayConnection record,
    DateTime revision,
  })
>
_created() async {
  final repository = _Repository();
  final runtime = _Runtime(repository);
  final handler = _OtherHandler();
  final service = ManagedConnectionService(
    repository: repository,
    runtime: runtime,
    executor: _Executor(),
    handlers: [handler],
  );
  final revision = DateTime.utc(2026);
  final record = await service.create(
    serverId: 1,
    serverRevision: revision,
    serverIdentity: 'same-host',
    serverAddress: '192.0.2.2',
    name: 'Original',
    typeId: 'test-only',
    draft: const _Draft(),
    progress: (_) {},
  );
  return (
    service: service,
    repository: repository,
    runtime: runtime,
    handler: handler,
    record: record,
    revision: revision,
  );
}

Future<
  ({
    ManagedConnectionService service,
    _Repository repository,
    _Runtime runtime,
    _Executor executor,
    String id,
    DateTime revision,
  })
>
_userFixture() async {
  final executor = _Executor();
  const handler = VlessRealityHandler();
  final prepared = await handler.prepare(
    const VlessRealityDraft(),
    tag: 'freely-user-test',
    executor: executor,
    serverAddress: '192.0.2.2',
  );
  final revision = DateTime.utc(2026);
  final repository = _Repository();
  final connection = ManagedXrayConnection(
    id: 'user-test',
    serverId: 1,
    name: 'Inbound',
    typeId: 'vless-reality',
    port: prepared.port,
    createdAt: revision,
    updatedAt: revision,
    status: ManagedConnectionStatus.configured,
  );
  await repository.saveIntent(
    ConnectionIntent(
      connection: connection,
      payloadVersion: prepared.payloadVersion,
      payload: prepared.payload,
      serverRevision: revision,
      serverIdentity: 'same-host',
    ),
  );
  final runtime = _Runtime(repository)
    ..config = {
      'inbounds': [prepared.inbound],
    };
  executor.socketOutput =
      'LISTEN 0 128 0.0.0.0:443 0.0.0.0:* users:(("xray",pid=8,fd=3))';
  return (
    service: ManagedConnectionService(
      repository: repository,
      executor: executor,
      runtime: runtime,
      handlers: const [handler],
    ),
    repository: repository,
    runtime: runtime,
    executor: executor,
    id: connection.id,
    revision: revision,
  );
}

void main() {
  test('export reads protected config with sudo without mutation', () async {
    final f = await _userFixture();
    await f.service.changeUser(
      id: f.id,
      name: 'Alice',
      serverRevision: f.revision,
      serverIdentity: 'same-host',
      progress: (_) {},
    );
    final user = (await f.service.users(f.id)).single;
    f.runtime
      ..requirePrivilegedInspect = true
      ..expectedSudoPassword = 'synthetic-sudo';
    final beforeApplies = f.runtime.applyCount;
    final beforeIntent = await f.repository.read(f.id);
    final link = await f.service.exportUser(
      id: f.id,
      userId: user.id,
      serverIdentity: 'same-host',
      serverAddress: '192.0.2.2',
      sudoPassword: 'synthetic-sudo',
    );
    expect(link, startsWith('vless://'));
    expect(f.runtime.applyCount, beforeApplies);
    expect((await f.repository.read(f.id)).payload, beforeIntent.payload);
  });

  test(
    'invalid C1 user name refuses before pending sibling reconciliation',
    () async {
      final f = await _userFixture();
      final intent = await f.repository.read(f.id);
      final c = intent.connection;
      final sibling = ConnectionIntent(
        connection: ManagedXrayConnection(
          id: 'pending-sibling',
          serverId: c.serverId,
          name: 'Sibling',
          typeId: c.typeId,
          port: 8443,
          createdAt: c.createdAt,
          updatedAt: c.updatedAt,
        ),
        payloadVersion: intent.payloadVersion,
        payload: intent.payload,
        serverRevision: f.revision,
        serverIdentity: 'same-host',
      );
      await f.repository.saveIntent(sibling);
      await f.repository.beginOperation(
        ConnectionPendingOperation(
          operationId: 'pending-sibling-operation',
          kind: ManagedConnectionOperationKind.update,
          original: sibling,
          candidate: sibling,
          serverRevision: f.revision,
          serverIdentity: 'same-host',
        ),
      );
      f.runtime.receiptStatus = XrayRuntimeApplyStatus.applied;
      await expectLater(
        f.service.changeUser(
          id: f.id,
          name: 'Bad\u0085name',
          serverRevision: f.revision,
          serverIdentity: 'same-host',
          progress: (_) {},
        ),
        throwsA(
          isA<ManagedConnectionException>().having(
            (e) => e.code,
            'code',
            ManagedConnectionError.invalidName,
          ),
        ),
      );
      expect(await f.repository.pending('pending-sibling'), isNotNull);
      expect(f.runtime.inspectCount, 0);
      expect(f.runtime.applyCount, 0);
      expect((await f.repository.read(f.id)).payload, intent.payload);
    },
  );
  for (final status in [
    ManagedConnectionStatus.creating,
    ManagedConnectionStatus.unknown,
  ]) {
    test(
      'export blocks hidden create intent with status ${status.name}',
      () async {
        final f = await _userFixture();
        final intent = await f.repository.read(f.id);
        final c = intent.connection;
        final hidden = ConnectionIntent(
          connection: ManagedXrayConnection(
            id: 'hidden-create',
            serverId: c.serverId,
            name: 'Creating',
            typeId: c.typeId,
            port: 8443,
            createdAt: c.createdAt,
            updatedAt: c.updatedAt,
            status: status,
            visible: false,
          ),
          payloadVersion: intent.payloadVersion,
          payload: intent.payload,
          serverRevision: f.revision,
          serverIdentity: 'same-host',
        );
        await f.repository.saveIntent(hidden);
        await expectLater(
          f.service.exportUser(
            id: f.id,
            userId: 'user',
            serverIdentity: 'same-host',
            serverAddress: '192.0.2.2',
          ),
          throwsA(
            isA<ManagedConnectionException>().having(
              (e) => e.code,
              'code',
              ManagedConnectionError.unconfirmed,
            ),
          ),
        );
        expect(f.runtime.inspectCount, 0);
        expect(f.runtime.applyCount, 0);
        expect(await f.repository.pending('hidden-create'), isNull);
        expect(
          (await f.repository.read('hidden-create')).connection.status,
          status,
        );
        expect(
          (await f.repository.read('hidden-create')).connection.visible,
          isFalse,
        );
      },
    );
  }

  test(
    'deleting one named user preserves other users and foreign configuration',
    () async {
      final f = await _userFixture();
      final original = await f.repository.read(f.id);
      final foreign = <String, Object?>{
        'tag': 'foreign',
        'protocol': 'freedom',
        'port': 8080,
        'settings': <String, Object?>{'unchanged': true},
      };
      f.runtime.config = {
        'inbounds': [
          ...f.runtime.config['inbounds']! as List<Object?>,
          foreign,
        ],
      };
      await f.service.changeUser(
        id: f.id,
        name: 'Alice',
        serverRevision: f.revision,
        serverIdentity: 'same-host',
        progress: (_) {},
      );
      await f.service.changeUser(
        id: f.id,
        name: 'Bob',
        serverRevision: f.revision,
        serverIdentity: 'same-host',
        progress: (_) {},
      );
      final before = await f.repository.read(f.id);
      final beforeData = jsonDecode(before.payload) as Map<String, dynamic>;
      final users = await f.service.users(f.id);
      final bob = (beforeData['users'] as List)
          .cast<Map<String, dynamic>>()
          .singleWhere((u) => u['name'] == 'Bob');
      await f.service.changeUser(
        id: f.id,
        userId: users.singleWhere((u) => u.name == 'Alice').id,
        serverRevision: f.revision,
        serverIdentity: 'same-host',
        progress: (_) {},
      );
      final afterData = jsonDecode(
        (await f.repository.read(f.id)).payload,
      ) as Map<String, dynamic>;
      expect((afterData['users'] as List).single, bob);
      expect(
        afterData['uuid'],
        (jsonDecode(original.payload) as Map<String, dynamic>)['uuid'],
      );
      expect((f.runtime.config['inbounds']! as List).last, foreign);
      expect(await f.repository.pending(f.id), isNull);
    },
  );

  test(
    'legacy extra users never become managed or exported credentials',
    () async {
      final f = await _userFixture();
      const handler = VlessRealityHandler();
      final intent = await f.repository.read(f.id);
      final data = jsonDecode(intent.payload) as Map<String, dynamic>;
      data['users'] = [
        {
          'id': 'c' * 32,
          'name': 'Injected',
          'uuid': '11111111-1111-4111-8111-111111111111',
        },
      ];
      final legacy = handler.decode(
        2,
        jsonEncode(data),
        tag: 'freely-user-test',
      );
      expect(handler.users(legacy), isEmpty);
      expect(
        () => handler.exportUser(
          legacy,
          userId: 'c' * 32,
          serverAddress: '192.0.2.2',
        ),
        throwsA(isA<ManagedConnectionException>()),
      );
      final added = handler.addUser(
        legacy,
        tag: 'freely-user-test',
        id: 'd' * 32,
        name: 'Explicit',
      );
      expect(handler.users(added).single.name, 'Explicit');
      final edited = await handler.prepareEdit(
        handler.editDraft(legacy),
        previous: legacy,
        tag: 'freely-user-test',
        executor: f.executor,
        serverAddress: '192.0.2.2',
        mainPid: 8,
      );
      expect(handler.users(edited), isEmpty);
      expect(
        () => handler.addUser(
          legacy,
          tag: 'freely-user-test',
          id: 'e' * 32,
          name: 'Alice\u0085',
        ),
        throwsA(isA<ManagedConnectionException>()),
      );
    },
  );
  test('export refuses unresolved pending sibling on same server', () async {
    final f = await _userFixture();
    await f.service.changeUser(
      id: f.id,
      name: 'Alice',
      serverRevision: f.revision,
      serverIdentity: 'same-host',
      progress: (_) {},
    );
    final intent = await f.repository.read(f.id);
    final c = intent.connection;
    final sibling = ConnectionIntent(
      connection: ManagedXrayConnection(
        id: 'sibling',
        serverId: c.serverId,
        name: 'Sibling',
        typeId: c.typeId,
        port: 8443,
        createdAt: c.createdAt,
        updatedAt: c.updatedAt,
      ),
      payloadVersion: intent.payloadVersion,
      payload: intent.payload,
      serverRevision: f.revision,
      serverIdentity: 'same-host',
    );
    await f.repository.saveIntent(sibling);
    await f.repository.beginOperation(
      ConnectionPendingOperation(
        operationId: 'sibling-pending',
        kind: ManagedConnectionOperationKind.update,
        original: sibling,
        candidate: sibling,
        serverRevision: f.revision,
        serverIdentity: 'same-host',
      ),
    );
    final user = (await f.service.users(f.id)).single;
    await expectLater(
      f.service.exportUser(
        id: f.id,
        userId: user.id,
        serverIdentity: 'same-host',
        serverAddress: '192.0.2.2',
      ),
      throwsA(isA<ManagedConnectionException>()),
    );
    expect(await f.repository.pending('sibling'), isNotNull);
  });

  test(
    'named users upgrade payload and export only selected credential with IPv6',
    () async {
      final f = await _userFixture();
      final legacy = await f.repository.read(f.id);
      expect(await f.service.users(f.id), isEmpty);
      expect(
        await f.service.changeUser(
          id: f.id,
          name: 'Alice & Иван',
          serverRevision: f.revision,
          serverIdentity: 'same-host',
          progress: (_) {},
        ),
        isTrue,
      );
      final current = await f.repository.read(f.id);
      expect(current.payloadVersion, 3);
      final data = jsonDecode(current.payload) as Map<String, dynamic>;
      final userData = (data['users'] as List).single as Map<String, dynamic>;
      final metadata = (await f.service.users(f.id)).single;
      expect(metadata.id, isNot(userData['uuid']));
      expect(metadata.toString(), isNot(contains(userData['uuid'] as String)));
      expect(data['uuid'], (jsonDecode(legacy.payload) as Map)['uuid']);
      final uri = Uri.parse(
        await f.service.exportUser(
          id: f.id,
          userId: metadata.id,
          serverIdentity: 'same-host',
          serverAddress: '2001:db8::1',
        ),
      );
      expect(uri.scheme, 'vless');
      expect(uri.host, '2001:db8::1');
      expect(uri.toString(), contains('@[2001:db8::1]:443'));
      expect(uri.port, 443);
      expect(uri.userInfo, userData['uuid']);
      expect(uri.fragment, Uri.encodeComponent(metadata.name));
      expect(Uri.decodeComponent(uri.fragment), metadata.name);
      expect(uri.queryParameters, {
        'encryption': 'none',
        'flow': 'xtls-rprx-vision',
        'type': 'tcp',
        'security': 'reality',
        'fp': 'chrome',
        'sni': 'www.microsoft.com',
        'pbk': 'B' * 43,
        'sid': data['shortId'],
      });
      expect(uri.toString(), isNot(contains('A' * 43)));
      expect(
        await f.service.changeUser(
          id: f.id,
          userId: metadata.id,
          serverRevision: f.revision,
          serverIdentity: 'same-host',
          progress: (_) {},
        ),
        isTrue,
      );
      expect(await f.service.users(f.id), isEmpty);
      final removed = await f.repository.read(f.id);
      final inbound = const VlessRealityHandler()
          .decode(
            removed.payloadVersion,
            removed.payload,
            tag: 'freely-user-test',
          )
          .inbound;
      expect((inbound['settings']! as Map)['clients'], hasLength(1));
    },
  );
  test(
    'pending named user preserves candidate and blocks retry and export',
    () async {
      final f = await _userFixture();
      final original = await f.repository.read(f.id);
      f.runtime.unconfirmed = true;
      await expectLater(
        f.service.changeUser(
          id: f.id,
          name: 'Alice',
          serverRevision: f.revision,
          serverIdentity: 'same-host',
          progress: (_) {},
        ),
        throwsA(isA<ManagedConnectionException>()),
      );
      expect((await f.repository.read(f.id)).payload, original.payload);
      final pending = await f.repository.pending(f.id);
      expect(pending, isNotNull);
      expect(
        (jsonDecode(pending!.candidate!.payload)
            as Map<String, dynamic>)['users'],
        hasLength(1),
      );
      await expectLater(
        f.service.changeUser(
          id: f.id,
          name: 'Alice',
          serverRevision: f.revision,
          serverIdentity: 'same-host',
          progress: (_) {},
        ),
        throwsA(isA<ManagedConnectionException>()),
      );
      await expectLater(
        f.service.exportUser(
          id: f.id,
          userId: 'missing',
          serverIdentity: 'same-host',
          serverAddress: '192.0.2.2',
        ),
        throwsA(isA<ManagedConnectionException>()),
      );
      expect(f.runtime.applyCount, 1);
    },
  );
  test('user mutation/export refuse stale identity and owned drift', () async {
    final f = await _userFixture();
    await expectLater(
      f.service.changeUser(
        id: f.id,
        name: 'Alice',
        serverRevision: f.revision,
        serverIdentity: 'other-host',
        progress: (_) {},
      ),
      throwsA(isA<ManagedConnectionException>()),
    );
    await expectLater(
      f.service.exportUser(
        id: f.id,
        userId: 'missing',
        serverIdentity: 'other-host',
        serverAddress: '192.0.2.2',
      ),
      throwsA(isA<ManagedConnectionException>()),
    );
    f.runtime.config = {'inbounds': <Object?>[]};
    await expectLater(
      f.service.changeUser(
        id: f.id,
        name: 'Alice',
        serverRevision: f.revision,
        serverIdentity: 'same-host',
        progress: (_) {},
      ),
      throwsA(isA<ManagedConnectionException>()),
    );
    await expectLater(
      f.service.exportUser(
        id: f.id,
        userId: 'missing',
        serverIdentity: 'same-host',
        serverAddress: '192.0.2.2',
      ),
      throwsA(isA<ManagedConnectionException>()),
    );
    expect(f.runtime.applyCount, 0);
  });
  test(
    'VLESS named users survive inbound edits and reject duplicates/corruption',
    () async {
      final f = await _userFixture();
      const handler = VlessRealityHandler();
      final intent = await f.repository.read(f.id);
      final previous = handler.decode(
        intent.payloadVersion,
        intent.payload,
        tag: 'freely-user-test',
      );
      final added = handler.addUser(
        previous,
        tag: 'freely-user-test',
        id: 'a' * 32,
        name: 'Alice',
      );
      expect(
        () => handler.addUser(
          added,
          tag: 'freely-user-test',
          id: 'b' * 32,
          name: 'Alice',
        ),
        throwsA(isA<ManagedConnectionException>()),
      );
      final edited = await handler.prepareEdit(
        handler.editDraft(added),
        previous: added,
        tag: 'freely-user-test',
        executor: f.executor,
        serverAddress: '192.0.2.2',
        mainPid: 8,
      );
      expect(edited.payloadVersion, 3);
      expect(edited.payload, added.payload);
      final data = jsonDecode(added.payload) as Map<String, dynamic>;
      data['users'] = [...(data['users'] as List), ...(data['users'] as List)];
      expect(
        () => handler.decode(3, jsonEncode(data), tag: 'freely-user-test'),
        throwsA(isA<ManagedConnectionException>()),
      );
      final empty = handler.deleteUser(
        added,
        tag: 'freely-user-test',
        userId: 'a' * 32,
      );
      final editedEmpty = await handler.prepareEdit(
        handler.editDraft(empty),
        previous: empty,
        tag: 'freely-user-test',
        executor: f.executor,
        serverAddress: '192.0.2.2',
        mainPid: 8,
      );
      expect(
        handler
            .decode(3, editedEmpty.payload, tag: 'freely-user-test')
            .payloadVersion,
        3,
      );
      expect(handler.users(editedEmpty), isEmpty);
    },
  );

  test(
    'update commits only confirmed candidate and uses fresh receipt ID',
    () async {
      final f = await _created();
      final prefill = await f.service.editDraft(f.record.id);
      expect(prefill.name, 'Original');
      expect((prefill.draft as _Draft).port, 8443);
      expect(
        await f.service.update(
          id: f.record.id,
          serverRevision: f.revision,
          serverIdentity: 'same-host',
          serverAddress: '192.0.2.2',
          name: 'Edited',
          draft: const _Draft(9443),
          progress: (_) {},
        ),
        isTrue,
      );
      final current = await f.repository.read(f.record.id);
      expect(current.connection.name, 'Edited');
      expect(current.connection.port, 9443);
      expect(current.connection.id, f.record.id);
      expect(current.connection.createdAt, f.record.createdAt);
      expect(f.runtime.operationIds.last, isNot(f.record.id));
      expect(await f.repository.pending(f.record.id), isNull);
    },
  );
  test(
    'name-only commit loss reconciles durable no-op without receipt',
    () async {
      final f = await _created();
      f.repository.failCommit = true;
      f.runtime.receiptStatus = XrayRuntimeApplyStatus.unconfirmed;
      await expectLater(
        f.service.update(
          id: f.record.id,
          serverRevision: f.revision,
          serverIdentity: 'same-host',
          serverAddress: '192.0.2.2',
          name: 'Renamed',
          draft: const _Draft(),
          progress: (_) {},
        ),
        throwsA(isA<ManagedConnectionException>()),
      );
      expect(f.runtime.applyCount, 1);
      final pending = (await f.repository.pending(f.record.id))!;
      expect(pending.localOnly, isTrue);
      expect(
        (await f.repository.read(f.record.id)).connection.name,
        'Original',
      );
      f.repository.failCommit = false;
      await f.service.inspectRecord(
        f.record,
        serverRevision: f.revision,
        serverIdentity: 'same-host',
      );
      expect((await f.repository.read(f.record.id)).connection.name, 'Renamed');
      expect(await f.repository.pending(f.record.id), isNull);
      expect(f.runtime.applyCount, 1);
    },
  );
  test('desired drift after journal rejects receiptless late no-op', () async {
    final f = await _created();
    f.repository.afterBegin = (operation) {
      final candidate = operation.candidate!;
      f.runtime.config = {
        'inbounds': [
          f.handler
              .decode(
                candidate.payloadVersion,
                candidate.payload,
                tag: f.record.tag,
              )
              .inbound,
        ],
      };
    };
    await expectLater(
      f.service.update(
        id: f.record.id,
        serverRevision: f.revision,
        serverIdentity: 'same-host',
        serverAddress: '192.0.2.2',
        name: 'Edited',
        draft: const _Draft(9443),
        progress: (_) {},
      ),
      throwsA(
        isA<ManagedConnectionException>().having(
          (e) => e.code,
          'code',
          ManagedConnectionError.conflict,
        ),
      ),
    );
    expect(f.runtime.applyCount, 1);
    expect(await f.repository.pending(f.record.id), isNull);
    expect((await f.repository.read(f.record.id)).connection.name, 'Original');
  });
  test(
    'lost update response retains original and reconciles same operation',
    () async {
      final f = await _created();
      f.runtime.loseResponse = true;
      await expectLater(
        f.service.update(
          id: f.record.id,
          serverRevision: f.revision,
          serverIdentity: 'same-host',
          serverAddress: '192.0.2.2',
          name: 'Edited',
          draft: const _Draft(9443),
          progress: (_) {},
        ),
        throwsA(isA<XrayRuntimeException>()),
      );
      expect(
        (await f.repository.read(f.record.id)).connection.name,
        'Original',
      );
      final operation = (await f.repository.pending(f.record.id))!;
      expect(operation.operationId, isNot(f.record.id));
      await f.service.inspectRecord(
        f.record,
        serverRevision: f.revision,
        serverIdentity: 'same-host',
      );
      expect((await f.repository.read(f.record.id)).connection.name, 'Edited');
      expect(await f.repository.pending(f.record.id), isNull);
      expect(f.runtime.applyCount, 2);
    },
  );
  test(
    'storage failure after confirmed apply retains durable candidate',
    () async {
      final f = await _created();
      f.repository.failCommit = true;
      await expectLater(
        f.service.update(
          id: f.record.id,
          serverRevision: f.revision,
          serverIdentity: 'same-host',
          serverAddress: '192.0.2.2',
          name: 'Edited',
          draft: const _Draft(9443),
          progress: (_) {},
        ),
        throwsA(isA<ManagedConnectionException>()),
      );
      expect(
        (await f.repository.read(f.record.id)).connection.name,
        'Original',
      );
      expect(await f.repository.pending(f.record.id), isNotNull);
      f.repository.failCommit = false;
      await f.service.inspectRecord(
        f.record,
        serverRevision: f.revision,
        serverIdentity: 'same-host',
      );
      expect((await f.repository.read(f.record.id)).connection.name, 'Edited');
      expect(f.runtime.applyCount, 2);
    },
  );
  test('unconfirmed edit blocks retry and preserves original', () async {
    final f = await _created();
    f.runtime.unconfirmed = true;
    f.runtime.receiptStatus = XrayRuntimeApplyStatus.unconfirmed;
    for (var attempt = 0; attempt < 2; attempt++) {
      await expectLater(
        f.service.update(
          id: f.record.id,
          serverRevision: f.revision,
          serverIdentity: 'same-host',
          serverAddress: '192.0.2.2',
          name: 'Edited',
          draft: const _Draft(9443),
          progress: (_) {},
        ),
        throwsA(
          isA<ManagedConnectionException>().having(
            (e) => e.code,
            'code',
            ManagedConnectionError.unconfirmed,
          ),
        ),
      );
    }
    expect(f.runtime.applyCount, 2);
    expect((await f.repository.read(f.record.id)).connection.name, 'Original');
    expect(await f.repository.pending(f.record.id), isNotNull);
  });
  test(
    'recovered edit keeps original canonical record and no pending retry',
    () async {
      final f = await _created();
      f.handler.isReady = false;
      expect(
        await f.service.update(
          id: f.record.id,
          serverRevision: f.revision,
          serverIdentity: 'same-host',
          serverAddress: '192.0.2.2',
          name: 'Edited',
          draft: const _Draft(9443),
          progress: (_) {},
        ),
        isFalse,
      );
      expect(
        (await f.repository.read(f.record.id)).connection.name,
        'Original',
      );
      expect(await f.repository.pending(f.record.id), isNull);
      expect(
        (f.runtime.config['inbounds']! as List).single,
        containsPair('port', 8443),
      );
    },
  );
  test(
    'delete confirms only selected owned contribution and local record',
    () async {
      final f = await _created();
      f.runtime.config['outbounds'] = [
        {'protocol': 'freedom'},
      ];
      (f.runtime.config['inbounds']! as List<Object?>).add({
        'tag': 'foreign',
        'port': 5555,
      });
      f.handler.isReady = false;
      expect(
        await f.service.delete(
          id: f.record.id,
          serverRevision: f.revision,
          serverIdentity: 'same-host',
          progress: (_) {},
        ),
        isTrue,
      );
      expect(await f.repository.list(1), isEmpty);
      expect(f.runtime.config['inbounds'], [
        {'tag': 'foreign', 'port': 5555},
      ]);
      expect(f.runtime.config['outbounds'], [
        {'protocol': 'freedom'},
      ]);
      expect(f.runtime.operationIds.last, isNot(f.record.id));
    },
  );
  test(
    'already absent delete completes locally even inactive without restart',
    () async {
      final f = await _created();
      f.runtime.config = {'inbounds': <Object?>[]};
      f.runtime.active = false;
      expect(
        await f.service.delete(
          id: f.record.id,
          serverRevision: f.revision,
          serverIdentity: 'same-host',
          progress: (_) {},
        ),
        isTrue,
      );
      expect(f.runtime.applyCount, 1);
      expect(await f.repository.list(1), isEmpty);
    },
  );
  test('foreign owned drift refuses deletion without submission', () async {
    final f = await _created();
    f.runtime.config = {
      'inbounds': [
        {'tag': f.record.tag, 'port': 9999},
      ],
    };
    await expectLater(
      f.service.delete(
        id: f.record.id,
        serverRevision: f.revision,
        serverIdentity: 'same-host',
        progress: (_) {},
      ),
      throwsA(isA<XrayRuntimeException>()),
    );
    expect(f.runtime.applyCount, 1);
    expect(await f.repository.pending(f.record.id), isNull);
    expect((await f.repository.list(1)).single.id, f.record.id);
  });
  test(
    'unknown provisional deletion does not discard canonical record',
    () async {
      final f = await _created();
      f.runtime.unconfirmed = true;
      f.runtime.receiptStatus = XrayRuntimeApplyStatus.unconfirmed;
      await expectLater(
        f.service.delete(
          id: f.record.id,
          serverRevision: f.revision,
          serverIdentity: 'same-host',
          progress: (_) {},
        ),
        throwsA(isA<ManagedConnectionException>()),
      );
      final current = await f.service.inspectRecord(
        f.record,
        serverRevision: f.revision,
        serverIdentity: 'same-host',
      );
      expect(current.visible, isTrue);
      expect(await f.repository.pending(f.record.id), isNotNull);
      expect((await f.repository.list(1)).single.id, f.record.id);
    },
  );
  test('confirmed lost delete reply reconciles without resubmission', () async {
    final f = await _created();
    f.handler.isReady = false;
    f.runtime.loseResponse = true;
    await expectLater(
      f.service.delete(
        id: f.record.id,
        serverRevision: f.revision,
        serverIdentity: 'same-host',
        progress: (_) {},
      ),
      throwsA(isA<XrayRuntimeException>()),
    );
    expect((await f.repository.list(1)).single.id, f.record.id);
    final current = await f.service.inspectRecord(
      f.record,
      serverRevision: f.revision,
      serverIdentity: 'same-host',
    );
    expect(current.visible, isFalse);
    expect(await f.repository.list(1), isEmpty);
    expect(f.runtime.applyCount, 2);
  });
  test('proven absence hides canonical row but retains its metadata', () async {
    final f = await _created();
    f.runtime.config = {'inbounds': <Object?>[]};
    final current = await f.service.inspectRecord(
      f.record,
      serverRevision: f.revision,
      serverIdentity: 'same-host',
    );
    expect(current.visible, isFalse);
    expect((await f.repository.read(f.record.id)).connection.visible, isFalse);
  });
  test(
    'VLESS edit preserves keys identity and pinned target for name-only draft',
    () async {
      final executor = _Executor();
      const handler = VlessRealityHandler();
      final previous = await handler.prepare(
        const VlessRealityDraft(),
        tag: 'freely-id',
        executor: executor,
        serverAddress: '192.0.2.2',
      );
      expect(previous.payloadVersion, 2);
      final draft = handler.editDraft(previous) as VlessRealityDraft;
      expect(draft.target, VlessRealityHandler.defaultTarget);
      executor.dnsOutput = '8.8.8.8\nFREELY_SELF\n192.0.2.2\n';
      final edited = await handler.prepareEdit(
        draft,
        previous: previous,
        tag: 'freely-id',
        executor: executor,
        serverAddress: '192.0.2.2',
        mainPid: 8,
      );
      expect(edited.inbound, previous.inbound);
      expect(edited.payload, previous.payload);
      expect(executor.keyCalls, 1);
    },
  );
  test(
    'VLESS legacy prefill permits only unchanged public IP and validated SNI',
    () async {
      final executor = _Executor();
      const handler = VlessRealityHandler();
      final current = await handler.prepare(
        const VlessRealityDraft(),
        tag: 'id',
        executor: executor,
        serverAddress: '192.0.2.2',
      );
      final legacyData = (jsonDecode(current.payload) as Map<String, dynamic>)
        ..remove('targetHostname');
      final previous = handler.decode(1, jsonEncode(legacyData), tag: 'id');
      expect(previous.inbound, isNot(contains('targetHostname')));
      final draft = handler.editDraft(previous) as VlessRealityDraft;
      expect(draft.target, '1.1.1.1');
      final edited = await handler.prepareEdit(
        draft,
        previous: previous,
        tag: 'id',
        executor: executor,
        serverAddress: '192.0.2.2',
        mainPid: 8,
      );
      expect(edited.inbound, previous.inbound);
      expect(executor.keyCalls, 1);
      await expectLater(
        handler.prepareEdit(
          const VlessRealityDraft(
            target: '8.8.8.8',
            serverName: 'www.microsoft.com',
          ),
          previous: previous,
          tag: 'id',
          executor: executor,
          serverAddress: '192.0.2.2',
          mainPid: 8,
        ),
        throwsA(
          isA<ManagedConnectionException>().having(
            (e) => e.code,
            'code',
            ManagedConnectionError.invalidTarget,
          ),
        ),
      );
      executor.tlsOutput = 'No ALPN negotiated';
      await expectLater(
        handler.prepareEdit(
          draft,
          previous: previous,
          tag: 'id',
          executor: executor,
          serverAddress: '192.0.2.2',
          mainPid: 8,
        ),
        throwsA(isA<ManagedConnectionException>()),
      );
    },
  );
  test(
    'literal legacy owned configuration remains editable and removable',
    () async {
      final executor = _Executor();
      const handler = VlessRealityHandler();
      final repository = _Repository();
      final runtime = _Runtime(repository);
      final service = ManagedConnectionService(
        repository: repository,
        runtime: runtime,
        executor: executor,
        handlers: [handler],
      );
      final revision = DateTime.utc(2026);
      final record = ManagedXrayConnection(
        id: 'legacy-id',
        serverId: 1,
        name: 'Legacy',
        typeId: 'vless-reality',
        port: 443,
        createdAt: revision,
        updatedAt: revision,
        status: ManagedConnectionStatus.configured,
      );
      final prepared = await handler.prepare(
        const VlessRealityDraft(),
        tag: record.tag,
        executor: executor,
        serverAddress: '192.0.2.2',
      );
      final data = (jsonDecode(prepared.payload) as Map<String, dynamic>)
        ..remove('targetHostname');
      repository.intents[record.id] = ConnectionIntent(
        connection: record,
        payloadVersion: 1,
        payload: jsonEncode(data),
        serverRevision: revision,
        serverIdentity: 'same-host',
      );
      final literal = <String, Object?>{
        'tag': record.tag,
        'listen': '0.0.0.0',
        'port': 443,
        'protocol': 'vless',
        'settings': {
          'clients': [
            {'id': data['uuid'], 'flow': 'xtls-rprx-vision'},
          ],
          'decryption': 'none',
        },
        'streamSettings': {
          'network': 'raw',
          'security': 'reality',
          'realitySettings': {
            'show': false,
            'target': '1.1.1.1:443',
            'xver': 0,
            'serverNames': ['www.microsoft.com'],
            'privateKey': data['privateKey'],
            'shortIds': [data['shortId']],
          },
        },
      };
      runtime.config = {
        'inbounds': [literal],
      };
      executor.socketOutput =
          'LISTEN 0 511 *:443 *:* users:(("xray",pid=8,fd=4)) v6only:0';
      final draft = (await service.editDraft(record.id)).draft;
      expect(
        await service.update(
          id: record.id,
          serverRevision: revision,
          serverIdentity: 'same-host',
          serverAddress: '192.0.2.2',
          name: 'Renamed',
          draft: draft,
          progress: (_) {},
        ),
        isTrue,
      );
      expect((runtime.config['inbounds']! as List).single, literal);
      expect(executor.keyCalls, 1);
      expect(runtime.applyCount, 0);
      executor.socketOutput = '';
      expect(
        await service.delete(
          id: record.id,
          serverRevision: revision,
          serverIdentity: 'same-host',
          progress: (_) {},
        ),
        isTrue,
      );
      expect(await repository.list(1), isEmpty);
    },
  );
  test(
    'VLESS unchanged-port edit excludes only current owned listener',
    () async {
      final executor = _Executor();
      const handler = VlessRealityHandler();
      final previous = await handler.prepare(
        const VlessRealityDraft(),
        tag: 'id',
        executor: executor,
        serverAddress: '192.0.2.2',
      );
      executor.socketOutput =
          'LISTEN 0 511 *:443 *:* users:(("xray",pid=8,fd=4)) v6only:0';
      expect(
        await handler.prepareEdit(
          handler.editDraft(previous),
          previous: previous,
          tag: 'id',
          executor: executor,
          serverAddress: '192.0.2.2',
          mainPid: 8,
        ),
        isA<PreparedConnection>(),
      );
      executor.socketOutput +=
          '\nLISTEN 0 511 127.0.0.1:443 *:* users:(("foreign",pid=9,fd=4))';
      await expectLater(
        handler.prepareEdit(
          handler.editDraft(previous),
          previous: previous,
          tag: 'id',
          executor: executor,
          serverAddress: '192.0.2.2',
          mainPid: 8,
        ),
        throwsA(
          isA<ManagedConnectionException>().having(
            (e) => e.code,
            'code',
            ManagedConnectionError.portBusy,
          ),
        ),
      );
    },
  );

  test('proven candidate rejection stays error after reconcile', () async {
    final repository = _Repository();
    final runtime = _Runtime(repository)..rejectValidation = true;
    final handler = _OtherHandler();
    final service = ManagedConnectionService(
      repository: repository,
      runtime: runtime,
      executor: _Executor(),
      handlers: [handler],
    );
    final revision = DateTime.utc(2026);
    await expectLater(
      service.create(
        serverId: 1,
        serverRevision: revision,
        serverIdentity: 'same-host',
        serverAddress: '192.0.2.2',
        name: 'Endpoint',
        typeId: 'test-only',
        draft: const _Draft(),
        progress: (_) {},
      ),
      throwsA(isA<XrayRuntimeException>()),
    );
    final record = (await repository.list(1)).single;
    expect(record.status, ManagedConnectionStatus.error);
    expect(
      (await service.inspectRecord(
        record,
        serverRevision: revision,
        serverIdentity: 'same-host',
      )).status,
      ManagedConnectionStatus.error,
    );
    runtime.rejectValidation = false;
    expect(
      (await service.create(
        serverId: 1,
        serverRevision: revision,
        serverIdentity: 'same-host',
        serverAddress: '192.0.2.2',
        name: 'Explicit new',
        typeId: 'test-only',
        draft: const _Draft(),
        progress: (_) {},
      )).status,
      ManagedConnectionStatus.configured,
    );
  });
  test(
    'DB failure after remote success reconciles same payload without reapply',
    () async {
      final repository = _Repository()..failStatus = true;
      final runtime = _Runtime(repository);
      final handler = _OtherHandler();
      final service = ManagedConnectionService(
        repository: repository,
        runtime: runtime,
        executor: _Executor(),
        handlers: [handler],
      );
      final revision = DateTime.utc(2026);
      await expectLater(
        service.create(
          serverId: 1,
          serverRevision: revision,
          serverIdentity: 'same-host',
          serverAddress: '192.0.2.2',
          name: 'Endpoint',
          typeId: 'test-only',
          draft: const _Draft(),
          progress: (_) {},
        ),
        throwsA(isA<ManagedConnectionException>()),
      );
      repository.failStatus = false;
      final record = (await repository.list(1)).single;
      expect(
        (await service.inspectRecord(
          record,
          serverRevision: revision,
          serverIdentity: 'same-host',
        )).status,
        ManagedConnectionStatus.configured,
      );
      expect(handler.preparations, 1);
      expect(runtime.applyCount, 1);
    },
  );

  test(
    'readiness drift invalidates configured evidence before persistence',
    () async {
      final repository = _Repository();
      final runtime = _Runtime(repository);
      final handler = _OtherHandler();
      final service = ManagedConnectionService(
        repository: repository,
        runtime: runtime,
        executor: _Executor(),
        handlers: [handler],
      );
      final revision = DateTime.utc(2026);
      final record = await service.create(
        serverId: 1,
        serverRevision: revision,
        serverIdentity: 'same-host',
        serverAddress: '192.0.2.2',
        name: 'Endpoint',
        typeId: 'test-only',
        draft: const _Draft(),
        progress: (_) {},
      );
      handler.onReady = () => runtime.digest = 'changed';
      expect(
        (await service.inspectRecord(
          record,
          serverRevision: revision,
          serverIdentity: 'same-host',
        )).status,
        ManagedConnectionStatus.unknown,
      );
      expect(
        (await repository.list(1)).single.status,
        ManagedConnectionStatus.unknown,
      );
      expect(runtime.applyCount, 1);
    },
  );
  test('ALPN evidence ignores forged certificate subject text', () async {
    final executor = _Executor()
      ..tlsOutput =
          'New, TLSv1.3\nsubject=CN=ALPN protocol: h2\n'
          'No ALPN negotiated\nVerify return code: 0 (ok)';
    await expectLater(
      const VlessRealityHandler().prepare(
        const VlessRealityDraft(),
        tag: 'id',
        executor: executor,
        serverAddress: '192.0.2.2',
      ),
      throwsA(isA<ManagedConnectionException>()),
    );
    expect(executor.keyCalls, 0);
  });
  test('IPv6 payload retains family and rejects IPv4-only readiness', () async {
    final executor = _Executor();
    const handler = VlessRealityHandler();
    final prepared = await handler.prepare(
      const VlessRealityDraft(),
      tag: 'id',
      executor: executor,
      serverAddress: '2001:db8::2',
    );
    expect(prepared.inbound['listen'], '::');
    executor.socketOutput = 'LISTEN 0 511 0.0.0.0:443 0.0.0.0:*';
    expect(await handler.ready(executor, prepared, mainPid: 8), isFalse);
    executor.socketOutput =
        'LISTEN 0 511 [::]:443 [::]:* users:(("xray",pid=8,fd=4))';
    expect(await handler.ready(executor, prepared, mainPid: 8), isTrue);
    expect(executor.commands.last, contains('ss -H -ltnpe6'));
    executor.socketOutput =
        'LISTEN 0 511 [::]:443 [::]:* users:(("other",pid=9,fd=4))';
    expect(await handler.ready(executor, prepared, mainPid: 8), isFalse);
    executor.socketOutput = 'LISTEN 0 511 [::]:443 [::]:*';
    await expectLater(
      handler.ready(executor, prepared, mainPid: 8),
      throwsA(
        isA<ManagedConnectionException>().having(
          (e) => e.code,
          'code',
          ManagedConnectionError.runtimeUnavailable,
        ),
      ),
    );
    executor.socketOutput =
        'LISTEN 0 511 [::]:443 [::]:* users:(("xray",pid=8,fd=4))';
    expect(
      await handler.ready(
        executor,
        prepared,
        mainPid: 8,
        privileged: true,
        sudoPassword: 'synthetic-sudo',
      ),
      isTrue,
    );
    expect(executor.commands.last, contains('/usr/bin/sudo -S'));
    expect(executor.commands.last, isNot(contains('synthetic-sudo')));
  });
  test(
    'IPv4 readiness accepts only proven dual-stack Core listeners',
    () async {
      final executor = _Executor();
      const handler = VlessRealityHandler();
      final prepared = await handler.prepare(
        const VlessRealityDraft(),
        tag: 'id',
        executor: executor,
        serverAddress: '192.0.2.2',
      );
      expect(prepared.inbound['listen'], '0.0.0.0');
      for (final address in ['0.0.0.0', '[::]', '*']) {
        executor.socketOutput =
            'LISTEN 0 511 $address:443 *:* '
            'users:(("xray",pid=8,fd=4)) ino:1 sk:1 v6only:0';
        expect(await handler.ready(executor, prepared, mainPid: 8), isTrue);
      }
      expect(executor.commands.last, contains('ss -H -ltnpe'));
      expect(executor.commands.last, isNot(contains('-ltnpe4')));
      for (final address in ['[::]', '*']) {
        executor.socketOutput =
            'LISTEN 0 511 $address:443 *:* '
            'users:(("xray",pid=8,fd=4)) ino:1 sk:1 v6only:1';
        expect(await handler.ready(executor, prepared, mainPid: 8), isFalse);
        executor.socketOutput =
            'LISTEN 0 511 $address:443 *:* '
            'users:(("other",pid=9,fd=4)) ino:1 sk:1 v6only:0';
        expect(await handler.ready(executor, prepared, mainPid: 8), isFalse);
        for (final details in ['', ' v6only:0 v6only:1']) {
          executor.socketOutput =
              'LISTEN 0 511 $address:443 *:* '
              'users:(("xray",pid=8,fd=4)) ino:1 sk:1$details';
          await expectLater(
            handler.ready(executor, prepared, mainPid: 8),
            throwsA(
              isA<ManagedConnectionException>().having(
                (e) => e.code,
                'code',
                ManagedConnectionError.runtimeUnavailable,
              ),
            ),
          );
        }
      }
      executor.socketOutput = 'LISTEN 0 511 *:443 *:* ino:1 sk:1 v6only:0';
      await expectLater(
        handler.ready(executor, prepared, mainPid: 8),
        throwsA(isA<ManagedConnectionException>()),
      );
      executor.socketOutput =
          'LISTEN 0 511 *:443 *:* '
          'users:(("fake v6only:0 ",pid=8,fd=4)) ino:1 sk:1';
      await expectLater(
        handler.ready(executor, prepared, mainPid: 8),
        throwsA(isA<ManagedConnectionException>()),
      );
      executor.socketOutput =
          'LISTEN 0 511 0.0.0.0:443 *:* users:(("xray",pid=8,fd=4))';
      expect(await handler.ready(executor, prepared, mainPid: 8), isTrue);
      executor.socketOutput =
          'LISTEN 0 511 127.0.0.1:443 *:* users:(("xray",pid=8,fd=4))';
      expect(await handler.ready(executor, prepared, mainPid: 8), isFalse);
      executor.socketOutput =
          'LISTEN 0 511 *:444 *:* users:(("xray",pid=8,fd=4)) v6only:0';
      expect(await handler.ready(executor, prepared, mainPid: 8), isFalse);
    },
  );
  test('ordinary names work; control names fail before preparation', () async {
    final repository = _Repository();
    final handler = _OtherHandler();
    final service = ManagedConnectionService(
      repository: repository,
      runtime: _Runtime(repository),
      executor: _Executor(),
      handlers: [handler],
    );
    for (final name in ['Office proxy 01', 'Домашний VPN']) {
      final result = await service.create(
        serverId: 1,
        serverRevision: DateTime.utc(2026),
        serverIdentity: 'same-host',
        serverAddress: '192.0.2.2',
        name: name,
        typeId: 'test-only',
        draft: const _Draft(),
        progress: (_) {},
      );
      expect(result.name, name);
    }
    await expectLater(
      service.create(
        serverId: 1,
        serverRevision: DateTime.utc(2026),
        serverIdentity: 'same-host',
        serverAddress: '192.0.2.2',
        name: 'Bad\nName',
        typeId: 'test-only',
        draft: const _Draft(),
        progress: (_) {},
      ),
      throwsA(
        isA<ManagedConnectionException>().having(
          (e) => e.code,
          'code',
          ManagedConnectionError.invalidName,
        ),
      ),
    );
    expect(handler.preparations, 2);
  });

  test(
    'REALITY validates TLS and preserves pinned defaults and stable codec',
    () async {
      final executor = _Executor();
      const handler = VlessRealityHandler();
      final prepared = await handler.prepare(
        const VlessRealityDraft(),
        tag: 'freely-id',
        executor: executor,
        serverAddress: '192.0.2.2',
      );
      expect(prepared.port, 443);
      expect(prepared.inbound['tag'], 'freely-id');
      final stream =
          prepared.inbound['streamSettings']! as Map<String, Object?>;
      expect(stream['network'], 'raw');
      expect(stream['security'], 'reality');
      expect(
        handler.decode(1, prepared.payload, tag: 'freely-id').inbound,
        prepared.inbound,
      );
      expect(prepared.toString(), isNot(contains('A' * 43)));
      expect(
        executor.commands.any(
          (c) => c.contains('sudo') || c.contains('insecure'),
        ),
        isFalse,
      );
      expect(executor.keyCalls, 1);
    },
  );
  for (final address in [
    '127.0.0.1',
    '10.1.1.1',
    '169.254.169.254',
    '100.64.0.1',
    '192.168.2.2',
    '::1',
    '::ffff:127.0.0.1',
    'fc00::1',
    '2001:db8::1',
  ]) {
    test('rejects unsafe target $address', () {
      expect(VlessRealityHandler.publicAddress(address), isFalse);
    });
  }
  for (final target in [
    'localhost',
    'https://site.com',
    'host.com;id',
    'user@site.com',
    '127.0.0.1',
    'good.com\nother.com',
  ]) {
    test('rejects non-hostname $target', () {
      expect(VlessRealityHandler.validHostname(target), isFalse);
    });
  }
  test('busy socket rejects before DNS/keys and checks IPv6 bind', () async {
    final executor = _Executor()..socketOutput = 'LISTEN 0 511 [::]:443 [::]:*';
    await expectLater(
      const VlessRealityHandler().prepare(
        const VlessRealityDraft(),
        tag: 'id',
        executor: executor,
        serverAddress: '192.0.2.2',
      ),
      throwsA(isA<ManagedConnectionException>()),
    );
    expect(executor.commands, [VlessRealityHandler.listenerCommand]);
  });
  test('invalid TLS evidence and private DNS fail without keys', () async {
    for (final output in [
      'TLSv1.2\nALPN protocol: h2\nVerify return code: 0 (ok)',
      'New, TLSv1.3\nALPN protocol: http/1.1\nVerify return code: 0 (ok)',
      'New, TLSv1.3\nALPN protocol: h2\nVerify return code: 20',
    ]) {
      final executor = _Executor()..tlsOutput = output;
      await expectLater(
        const VlessRealityHandler().prepare(
          const VlessRealityDraft(),
          tag: 'id',
          executor: executor,
          serverAddress: '192.0.2.2',
        ),
        throwsA(isA<ManagedConnectionException>()),
      );
      expect(executor.keyCalls, 0);
    }
    final executor = _Executor()
      ..dnsOutput = '169.254.169.254\nFREELY_SELF\n192.0.2.2\n';
    await expectLater(
      const VlessRealityHandler().prepare(
        const VlessRealityDraft(),
        tag: 'id',
        executor: executor,
        serverAddress: '192.0.2.2',
      ),
      throwsA(isA<ManagedConnectionException>()),
    );
    expect(executor.commands.length, 2);
  });
  test('generic lifecycle persists before apply with alternate handler; '
      'reconcile is no-op', () async {
    final repository = _Repository();
    final runtime = _Runtime(repository);
    final handler = _OtherHandler();
    final service = ManagedConnectionService(
      repository: repository,
      runtime: runtime,
      executor: _Executor(),
      handlers: [handler],
    );
    final revision = DateTime.utc(2026);
    final stages = <ConnectionCreationStage>[];
    final record = await service.create(
      serverId: 1,
      serverRevision: revision,
      serverIdentity: 'same-host',
      serverAddress: '192.0.2.2',
      name: 'Endpoint',
      typeId: 'test-only',
      draft: const _Draft(),
      progress: stages.add,
    );
    expect(record.status, ManagedConnectionStatus.configured);
    expect(stages, ConnectionCreationStage.values);
    final same = await service.inspectRecord(
      record,
      serverRevision: revision,
      serverIdentity: 'same-host',
    );
    expect(same.status, ManagedConnectionStatus.configured);
    expect(runtime.applyCount, 1);
    expect(handler.preparations, 1);
    expect(
      (await service.inspectRecord(
        record,
        serverRevision: revision.add(const Duration(days: 1)),
        serverIdentity: 'same-host',
      )).status,
      ManagedConnectionStatus.configured,
    );
    expect(
      (await service.inspectRecord(
        record,
        serverRevision: revision,
        serverIdentity: 'changed-host',
      )).status,
      ManagedConnectionStatus.unknown,
    );
    runtime.active = false;
    expect(
      (await service.inspectRecord(
        record,
        serverRevision: revision,
        serverIdentity: 'same-host',
      )).status,
      ManagedConnectionStatus.inactive,
    );
  });
  test(
    'unknown submission blocks mutation until read-only confirmation',
    () async {
      final repository = _Repository();
      final runtime = _Runtime(repository)..unconfirmed = true;
      final handler = _OtherHandler();
      final service = ManagedConnectionService(
        repository: repository,
        runtime: runtime,
        executor: _Executor(),
        handlers: [handler],
      );
      final revision = DateTime.utc(2026);
      final record = await service.create(
        serverId: 1,
        serverRevision: revision,
        serverIdentity: 'same-host',
        serverAddress: '192.0.2.2',
        name: 'Endpoint',
        typeId: 'test-only',
        draft: const _Draft(),
        progress: (_) {},
      );
      expect(record.status, ManagedConnectionStatus.unknown);
      runtime.config = {'inbounds': <Object?>[]};
      await expectLater(
        service.create(
          serverId: 1,
          serverRevision: revision,
          serverIdentity: 'same-host',
          serverAddress: '192.0.2.2',
          name: 'Second',
          typeId: 'test-only',
          draft: const _Draft(),
          progress: (_) {},
        ),
        throwsA(
          isA<ManagedConnectionException>().having(
            (e) => e.code,
            'code',
            ManagedConnectionError.unconfirmed,
          ),
        ),
      );
      expect(runtime.applyCount, 1);
      expect(handler.preparations, 1);
    },
  );
}
