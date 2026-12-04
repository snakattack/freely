import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/core/storage/encrypted_database_session.dart';
import 'package:freely/core/storage/storage_providers.dart';
import 'package:freely/features/servers/application/servers_controller.dart';
import 'package:freely/features/servers/data/server_master_key.dart';
import 'package:freely/features/servers/data/server_sqlite_repository.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/xray_connections/application/managed_connections_controller.dart';
import 'package:freely/features/xray_connections/data/managed_connection_repository.dart';
import 'package:freely/features/xray_connections/domain/managed_connection.dart';
import 'package:freely/features/xray_connections/protocols/vless_reality/vless_reality_handler.dart';
import 'package:sqlite3/sqlite3.dart';

class _Keys implements ServerMasterKeyStore {
  String? key;
  @override
  Future<String?> read() async => key;
  @override
  Future<void> write(String value) async {
    key = value;
  }
}

const _draft = ServerDraft(
  name: 'Synthetic',
  ip: '192.0.2.2',
  port: '22',
  user: 'test',
  authMethod: ServerAuthMethod.password,
  password: 'synthetic-server-secret',
);
ConnectionIntent _intent(Server server, String id) => ConnectionIntent(
  connection: ManagedXrayConnection(
    id: id,
    serverId: server.id,
    name: 'Connection',
    typeId: 'unknown-future-type',
    port: 443,
    createdAt: server.createdAt,
    updatedAt: server.updatedAt,
  ),
  payloadVersion: 99,
  payload: 'synthetic-restricted-payload-sentinel',
  serverRevision: server.updatedAt,
  serverIdentity: 'same-host',
);
ConnectionPendingOperation _operation(
  ConnectionIntent original,
  String id, {
  bool delete = false,
}) => ConnectionPendingOperation(
  operationId: id,
  kind: delete
      ? ManagedConnectionOperationKind.delete
      : ManagedConnectionOperationKind.update,
  original: original,
  serverRevision: original.serverRevision,
  serverIdentity: original.serverIdentity,
  candidate: delete
      ? null
      : ConnectionIntent(
          connection: ManagedXrayConnection(
            id: original.connection.id,
            serverId: original.connection.serverId,
            name: 'Edited',
            typeId: original.connection.typeId,
            port: 8443,
            createdAt: original.connection.createdAt,
            updatedAt: original.connection.updatedAt.add(
              const Duration(seconds: 1),
            ),
          ),
          payloadVersion: 2,
          payload: 'synthetic-pending-private-sentinel',
          serverRevision: original.serverRevision,
          serverIdentity: original.serverIdentity,
        ),
);

void main() {
  test(
    'named credentials remain encrypted across pending commit and reopen',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'freely-user-credentials-',
      );
      final keys = _Keys();
      try {
        final session = await EncryptedDatabaseSession.open(
          directory: directory,
          keyStore: keys,
        );
        final servers = EncryptedServerRepository.fromSession(session);
        final connections = EncryptedManagedConnectionRepository(session);
        final server = await servers.addServer(_draft);
        final metadata = ManagedXrayConnection(
          id: 'user-inbound',
          serverId: server.id,
          name: 'User inbound',
          typeId: 'vless-reality',
          port: 443,
          createdAt: server.createdAt,
          updatedAt: server.updatedAt,
          status: ManagedConnectionStatus.configured,
        );
        final configuration = VlessRealityConfiguration(
          port: 443,
          uuid: '12345678-1234-4234-8234-123456789abc',
          privateKey: 'A' * 43,
          publicKey: 'B' * 43,
          shortId: '1234567890abcdef',
          targetAddress: '1.1.1.1',
          targetHostname: 'example.com',
          serverName: 'example.com',
          listen: '0.0.0.0',
        );
        const handler = VlessRealityHandler();
        final previous = handler.decode(
          2,
          configuration.encode(),
          tag: metadata.tag,
        );
        final prepared = handler.addUser(
          previous,
          tag: metadata.tag,
          id: 'c' * 32,
          name: 'Synthetic named user',
        );
        final original = ConnectionIntent(
          connection: metadata,
          payloadVersion: previous.payloadVersion,
          payload: previous.payload,
          serverRevision: server.updatedAt,
          serverIdentity: 'same-host',
        );
        final candidate = ConnectionIntent(
          connection: ManagedXrayConnection(
            id: metadata.id,
            serverId: server.id,
            name: metadata.name,
            typeId: metadata.typeId,
            port: metadata.port,
            createdAt: metadata.createdAt,
            updatedAt: metadata.updatedAt.add(const Duration(seconds: 1)),
          ),
          payloadVersion: prepared.payloadVersion,
          payload: prepared.payload,
          serverRevision: server.updatedAt,
          serverIdentity: 'same-host',
        );
        await connections.saveIntent(original);
        await connections.beginOperation(
          ConnectionPendingOperation(
            operationId: 'd' * 32,
            kind: ManagedConnectionOperationKind.update,
            original: original,
            candidate: candidate,
            serverRevision: server.updatedAt,
            serverIdentity: 'same-host',
          ),
        );
        expect((await connections.read(metadata.id)).payload, previous.payload);
        final savedKey = keys.key;
        await connections.close();
        await servers.close();
        await session.release();
        final path = '${directory.path}${Platform.pathSeparator}servers.db';
        final fileContents = utf8.decode(
          await File(path).readAsBytes(),
          allowMalformed: true,
        );
        final data = jsonDecode(prepared.payload) as Map<String, dynamic>;
        final users = data['users'] as List<dynamic>;
        final uuid = (users.single as Map<String, dynamic>)['uuid'] as String;
        expect(fileContents, isNot(contains(uuid)));
        expect(fileContents, isNot(contains(configuration.privateKey)));
        expect(fileContents, isNot(contains('Synthetic named user')));
        final reopened = await EncryptedDatabaseSession.open(
          directory: directory,
          keyStore: keys,
        );
        final reader = EncryptedManagedConnectionRepository(reopened);
        expect(keys.key, savedKey);
        final pending = (await reader.pending(metadata.id))!;
        expect(pending.candidate!.payload, prepared.payload);
        expect((await reader.read(metadata.id)).payloadVersion, 2);
        await reader.commitOperation(
          pending.operationId,
          serverRevision: server.updatedAt,
          serverIdentity: 'same-host',
        );
        final committed = await reader.read(metadata.id);
        expect(committed.payloadVersion, 3);
        final decoded = handler.decode(3, committed.payload, tag: metadata.tag);
        expect(handler.users(decoded).single.name, 'Synthetic named user');
        expect(handler.users(decoded).single.id, 'c' * 32);
        expect(committed.payload, prepared.payload);
        expect(await reader.pending(metadata.id), isNull);
        expect(
          reopened.database.select('PRAGMA user_version').single.values.single,
          5,
        );
        await reader.close();
        await reopened.release();
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'schema3 migration preserves rows secrets pins and ambiguous metadata',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'freely-schema3-',
      );
      final keys = _Keys();
      try {
        final session = await EncryptedDatabaseSession.open(
          directory: directory,
          keyStore: keys,
        );
        final servers = EncryptedServerRepository.fromSession(session);
        final connections = EncryptedManagedConnectionRepository(session);
        final server = await servers.addServer(_draft);
        final pin = ServerHostKey(
          endpoint: ServerEndpoint(ip: server.ip, port: server.port),
          type: 'ssh-ed25519',
          fingerprint: 'SHA256:${'A' * 43}',
        );
        await servers.trustHostKey(
          serverId: server.id,
          expectedUpdatedAt: server.updatedAt,
          hostKey: pin,
        );
        for (final status in [
          ManagedConnectionStatus.configured,
          ManagedConnectionStatus.unknown,
          ManagedConnectionStatus.creating,
          ManagedConnectionStatus.error,
        ]) {
          await connections.saveIntent(_intent(server, status.name));
          await connections.setStatus(status.name, status);
        }
        await connections.close();
        await servers.close();
        await session.release();
        final path = '${directory.path}${Platform.pathSeparator}servers.db';
        sqlite3.open(path)
          ..execute('PRAGMA key = "x\'${keys.key}\'"')
          ..execute('DROP TABLE connection_profiles')
          ..execute('DROP TABLE managed_connection_operations')
          ..execute('ALTER TABLE managed_connections DROP COLUMN visible')
          ..execute('PRAGMA user_version = 3')
          ..close();
        final reopened = await EncryptedDatabaseSession.open(
          directory: directory,
          keyStore: keys,
        );
        final reader = EncryptedManagedConnectionRepository(reopened);
        final serverReader = EncryptedServerRepository.fromSession(reopened);
        expect(
          reopened.database.select('PRAGMA user_version').single.values.single,
          5,
        );
        expect(
          (await serverReader.readServerDraft(server.id)).password,
          _draft.password,
        );
        expect(
          (await serverReader.readHostKey(pin.endpoint))!.fingerprint,
          pin.fingerprint,
        );
        final records = await reader.list(server.id);
        expect(
          records.where((r) => r.visible).map((r) => r.id),
          containsAll(['configured', 'unknown']),
        );
        expect(
          records.where((r) => !r.visible).map((r) => r.id),
          containsAll(['creating', 'error']),
        );
        expect(
          (await reader.read('unknown')).payload,
          _intent(server, 'unknown').payload,
        );
        await reader.close();
        await serverReader.close();
        await reopened.release();
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'encrypted pending journal survives reopen and commits atomically',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'freely-pending-',
      );
      final keys = _Keys();
      try {
        final session = await EncryptedDatabaseSession.open(
          directory: directory,
          keyStore: keys,
        );
        final servers = EncryptedServerRepository.fromSession(session);
        final connections = EncryptedManagedConnectionRepository(session);
        final server = await servers.addServer(_draft);
        final original = _intent(server, 'one');
        await connections.saveIntent(original);
        final operation = _operation(original, 'a' * 32);
        await connections.beginOperation(operation);
        expect((await connections.read('one')).connection.name, 'Connection');
        expect((await connections.read('one')).payload, original.payload);
        await connections.close();
        await servers.close();
        await session.release();
        final file = File(
          '${directory.path}${Platform.pathSeparator}servers.db',
        );
        expect(
          utf8.decode(await file.readAsBytes(), allowMalformed: true),
          isNot(contains('synthetic-pending-private-sentinel')),
        );
        final reopened = await EncryptedDatabaseSession.open(
          directory: directory,
          keyStore: keys,
        );
        final reader = EncryptedManagedConnectionRepository(reopened);
        expect((await reader.pending('one'))!.operationId, 'a' * 32);
        expect(
          (await reader.pending('one'))!.candidate!.payload,
          'synthetic-pending-private-sentinel',
        );
        await reader.commitOperation(
          'a' * 32,
          serverRevision: server.updatedAt,
          serverIdentity: 'same-host',
        );
        expect((await reader.read('one')).connection.name, 'Edited');
        expect((await reader.read('one')).connection.port, 8443);
        expect((await reader.read('one')).connection.visible, isTrue);
        expect(await reader.pending('one'), isNull);
        await reader.close();
        await reopened.release();
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'pending CAS rejects stale revision host identity and concurrent intent',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'freely-pending-cas-',
      );
      try {
        final session = await EncryptedDatabaseSession.open(
          directory: directory,
          keyStore: _Keys(),
        );
        final servers = EncryptedServerRepository.fromSession(session);
        final connections = EncryptedManagedConnectionRepository(session);
        final server = await servers.addServer(_draft);
        final original = _intent(server, 'one');
        await connections.saveIntent(original);
        await connections.beginOperation(_operation(original, 'a' * 32));
        await expectLater(
          connections.beginOperation(_operation(original, 'b' * 32)),
          throwsA(isA<ManagedConnectionException>()),
        );
        await expectLater(
          connections.commitOperation(
            'a' * 32,
            serverRevision: server.updatedAt,
            serverIdentity: 'other-host',
          ),
          throwsA(isA<ManagedConnectionException>()),
        );
        await servers.updateServer(server.id, _draft);
        await expectLater(
          connections.commitOperation(
            'a' * 32,
            serverRevision: server.updatedAt,
            serverIdentity: 'same-host',
          ),
          throwsA(isA<ManagedConnectionException>()),
        );
        expect((await connections.read('one')).connection.name, 'Connection');
        final current = (await servers.listServers()).single;
        await connections.rejectOperation(
          'a' * 32,
          serverRevision: current.updatedAt,
          serverIdentity: 'same-host',
        );
        expect((await connections.read('one')).payload, original.payload);
        expect(await connections.pending('one'), isNull);
        final refreshed = ConnectionIntent(
          connection: (await connections.read('one')).connection,
          payloadVersion: original.payloadVersion,
          payload: original.payload,
          serverRevision: current.updatedAt,
          serverIdentity: 'same-host',
        );
        await connections.beginOperation(
          _operation(refreshed, 'c' * 32, delete: true),
        );
        expect((await connections.list(server.id)).single.id, 'one');
        await connections.commitOperation(
          'c' * 32,
          serverRevision: current.updatedAt,
          serverIdentity: 'same-host',
        );
        expect(await connections.list(server.id), isEmpty);
        expect(await connections.pending('one'), isNull);
        await connections.saveIntent(_intent(current, 'two'));
        await connections.beginOperation(
          _operation(_intent(current, 'two'), 'd' * 32),
        );
        await servers.deleteServer(server.id);
        expect(
          session.database.select(
            'SELECT * FROM managed_connection_operations',
          ),
          isEmpty,
        );
        await connections.close();
        await servers.close();
        await session.release();
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  test('last consumers release single shared encrypted session', () async {
    final directory = await Directory.systemTemp.createTemp(
      'freely-shared-consumers-',
    );
    final session = await EncryptedDatabaseSession.open(
      directory: directory,
      keyStore: _Keys(),
    );
    final container = ProviderContainer(
      overrides: [
        encryptedDatabaseSessionProvider.overrideWith((ref) async {
          ref.onDispose(() {
            unawaited(session.release());
          });
          return session;
        }),
      ],
    );
    try {
      final serverSubscription = container.listen(
        serversControllerProvider,
        (_, _) {},
      );
      final connectionSubscription = container.listen(
        managedConnectionRepositoryProvider,
        (_, _) {},
      );
      await container.read(serversControllerProvider.future);
      await container.read(managedConnectionRepositoryProvider.future);
      serverSubscription.close();
      await container.pump();
      session.ensureOpen();
      connectionSubscription.close();
      await container.pump();
      await container.pump();
      expect(session.ensureOpen, throwsA(isA<EncryptedStorageException>()));
    } finally {
      container.dispose();
      await directory.delete(recursive: true);
    }
  });

  test(
    'shared encrypted leases, parent cascade, revision invalidation and reopen',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'freely-managed-storage-',
      );
      final keys = _Keys();
      try {
        final session = await EncryptedDatabaseSession.open(
          directory: directory,
          keyStore: keys,
        );
        final servers = EncryptedServerRepository.fromSession(session);
        final connections = EncryptedManagedConnectionRepository(session);
        await session.release();
        final first = await servers.addServer(_draft);
        final second = await servers.addServer(_draft);
        await connections.saveIntent(_intent(first, 'one'));
        await connections.saveIntent(_intent(second, 'two'));
        await connections.setStatus('two', ManagedConnectionStatus.configured);
        await servers.updateServer(second.id, _draft);
        expect(
          (await connections.list(second.id)).single.status,
          ManagedConnectionStatus.unknown,
        );
        await servers.deleteServer(first.id);
        expect(await connections.list(first.id), isEmpty);
        expect((await connections.read('two')).payloadVersion, 99);
        await servers.close();
        expect((await connections.list(second.id)).single.id, 'two');
        await connections.close();
        final file = File(
          '${directory.path}${Platform.pathSeparator}servers.db',
        );
        expect(
          utf8.decode(await file.readAsBytes(), allowMalformed: true),
          isNot(contains('synthetic-restricted-payload-sentinel')),
        );
        final reopened = await EncryptedDatabaseSession.open(
          directory: directory,
          keyStore: keys,
        );
        final reader = EncryptedManagedConnectionRepository(reopened);
        await reopened.release();
        expect(
          (await reader.read('two')).payload,
          'synthetic-restricted-payload-sentinel',
        );
        await reader.close();
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'schema2 migration preserves secrets; corruption rejected without reset',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'freely-managed-migration-',
      );
      final keys = _Keys();
      try {
        final repository = await EncryptedServerRepository.open(
          directory: directory,
          keyStore: keys,
        );
        final server = await repository.addServer(_draft);
        await repository.close();
        final path = '${directory.path}${Platform.pathSeparator}servers.db';
        sqlite3.open(path)
          ..execute('PRAGMA key = "x\'${keys.key}\'"')
          ..execute('DROP TABLE connection_profiles')
          ..execute('DROP TABLE managed_connection_operations')
          ..execute('DROP TABLE managed_connections')
          ..execute('PRAGMA user_version = 2')
          ..close();
        final session = await EncryptedDatabaseSession.open(
          directory: directory,
          keyStore: keys,
        );
        final servers = EncryptedServerRepository.fromSession(session);
        expect(
          (await servers.readServerDraft(server.id)).password,
          _draft.password,
        );
        expect(
          session.database.select('PRAGMA user_version').single.values.single,
          5,
        );
        await servers.close();
        await session.release();
        sqlite3.open(path)
          ..execute('PRAGMA key = "x\'${keys.key}\'"')
          ..execute(
            'ALTER TABLE managed_connections ADD COLUMN unexpected TEXT',
          )
          ..close();
        await expectLater(
          EncryptedDatabaseSession.open(directory: directory, keyStore: keys),
          throwsA(isA<EncryptedStorageException>()),
        );
        final checked = sqlite3.open(path)
          ..execute('PRAGMA key = "x\'${keys.key}\'"');
        expect(
          checked.select('SELECT password FROM servers').single['password'],
          _draft.password,
        );
        checked.close();
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );
}
