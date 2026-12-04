import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/core/storage/encrypted_database_session.dart';
import 'package:freely/core/storage/storage_providers.dart';
import 'package:freely/features/connections/data/connection_profile_repository.dart';
import 'package:freely/features/connections/domain/connection_profile.dart';
import 'package:freely/features/servers/data/server_master_key.dart';
import 'package:freely/features/servers/data/server_sqlite_repository.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/xray_connections/data/managed_connection_repository.dart';
import 'package:freely/features/xray_connections/domain/managed_connection.dart';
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

const _uuid = '12345678-1234-4234-8234-123456789abc';
String get _uri =>
    'vless://$_uuid@vpn.example.com:443?encryption=none&flow=xtls-rprx-vision&type=tcp&security=reality&fp=chrome&sni=www.microsoft.com&pbk=${'A' * 43}&sid=abcdef0123456789#Alice';
const _draft = ServerDraft(
  name: 'Synthetic server',
  ip: '192.0.2.2',
  port: '22',
  user: 'test',
  authMethod: ServerAuthMethod.password,
  password: 'synthetic-server-secret',
);
Database _open(Directory directory, _Keys keys) =>
    sqlite3.open('${directory.path}${Platform.pathSeparator}servers.db')
      ..execute('PRAGMA key = "x\'${keys.key}\'"');

void main() {
  late Directory directory;
  late _Keys keys;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('freely-profiles-');
    keys = _Keys();
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });

  test('encrypted profile reopens with safe summaries', () async {
    final session = await EncryptedDatabaseSession.open(
      directory: directory,
      keyStore: keys,
    );
    final repository = EncryptedConnectionProfileRepository(session);
    final saved = await repository.importUri(_uri);
    expect(saved.id, isNot(_uuid));
    expect((await repository.list()).single.id, saved.id);
    final detail = await repository.read(saved.id);
    expect((detail.parameters as VlessRealityParameters).uuid, _uuid);
    await session.release();
    expect((await repository.list()).single.name, 'Alice');
    await repository.close();
    await repository.close();
    expect(session.ensureOpen, throwsA(isA<EncryptedStorageException>()));
    final disk = utf8.decode(
      await File('${directory.path}${Platform.pathSeparator}servers.db')
          .readAsBytes(),
      allowMalformed: true,
    );
    expect(disk, isNot(contains('SQLite format 3')));
    expect(disk, isNot(contains(_uuid)));
    expect(disk, isNot(contains('A' * 43)));
    expect(disk, isNot(contains('vless://')));
    final reopened = await EncryptedDatabaseSession.open(
      directory: directory,
      keyStore: keys,
    );
    final reader = EncryptedConnectionProfileRepository(reopened);
    expect(
      (await reader.list()).single.revision,
      DateTime.fromMillisecondsSinceEpoch(
        saved.revision.millisecondsSinceEpoch,
        isUtc: true,
      ),
    );
    expect((await reader.read(saved.id)).summary.id, saved.id);
    expect(
      reopened.database.select('PRAGMA user_version').single.values.single,
      5,
    );
    await reader.close();
    await reopened.release();
  });
  test(
    'invalid import and storage failure never return partially saved profile',
    () async {
      final session = await EncryptedDatabaseSession.open(
        directory: directory,
        keyStore: keys,
      );
      final repository = EncryptedConnectionProfileRepository(session);
      await expectLater(
        repository.importUri('vless://sensitive-invalid-input'),
        throwsA(isA<ConnectionProfileException>()),
      );
      expect(await repository.list(), isEmpty);
      session.database.execute(
        'CREATE TRIGGER reject_profile BEFORE INSERT ON connection_profiles '
        "BEGIN SELECT RAISE(ABORT, 'synthetic-private-error'); END",
      );
      await expectLater(
        repository.importUri(_uri),
        throwsA(
          isA<ConnectionProfileException>()
              .having((e) => e.code, 'code', ConnectionProfileError.storage)
              .having(
                (e) => e.toString(),
                'redacted',
                isNot(contains('synthetic-private-error')),
              ),
        ),
      );
      expect(await repository.list(), isEmpty);
      session.database.execute('DROP TRIGGER reject_profile');
      final saved = await repository.importUri(_uri);
      session.database.execute(
        'UPDATE connection_profiles SET payload = ? WHERE id = ?',
        ['synthetic-invalid-private-data', saved.id],
      );
      expect((await repository.list()).single.id, saved.id);
      await expectLater(
        repository.read(saved.id),
        throwsA(
          isA<ConnectionProfileException>().having(
            (e) => e.code,
            'code',
            ConnectionProfileError.storage,
          ),
        ),
      );
      await repository.close();
      await expectLater(
        repository.importUri(_uri),
        throwsA(
          isA<ConnectionProfileException>().having(
            (e) => e.code,
            'code',
            ConnectionProfileError.storage,
          ),
        ),
      );
      await session.release();
    },
  );
  test(
    'atomic v4 migration preserves all existing tables values and master key',
    () async {
      final session = await EncryptedDatabaseSession.open(
        directory: directory,
        keyStore: keys,
      );
      final servers = EncryptedServerRepository.fromSession(session);
      final managed = EncryptedManagedConnectionRepository(session);
      final server = await servers.addServer(_draft);
      await servers.trustHostKey(
        serverId: server.id,
        expectedUpdatedAt: server.updatedAt,
        hostKey: ServerHostKey(
          endpoint: ServerEndpoint(ip: server.ip, port: server.port),
          type: 'ssh-ed25519',
          fingerprint: 'SHA256:${'A' * 43}',
        ),
      );
      final original = ConnectionIntent(
        connection: ManagedXrayConnection(
          id: 'inbound',
          serverId: server.id,
          name: 'Saved inbound',
          typeId: 'future-type',
          port: 8443,
          createdAt: server.createdAt,
          updatedAt: server.updatedAt,
        ),
        payloadVersion: 99,
        payload: 'synthetic-inbound-secret',
        serverRevision: server.updatedAt,
        serverIdentity: 'synthetic-pin',
      );
      await managed.saveIntent(original);
      await managed.beginOperation(
        ConnectionPendingOperation(
          operationId: 'b' * 32,
          kind: ManagedConnectionOperationKind.delete,
          original: original,
          serverRevision: server.updatedAt,
          serverIdentity: original.serverIdentity,
        ),
      );
      final snapshot = <String, List<Map<String, Object?>>>{};
      for (final table in [
        'servers',
        'ssh_host_keys',
        'managed_connections',
        'managed_connection_operations',
      ]) {
        snapshot[table] = session.database
            .select('SELECT * FROM $table')
            .map(Map<String, Object?>.from)
            .toList();
      }
      await managed.close();
      await servers.close();
      await session.release();
      _open(directory, keys)
        ..execute('DROP TABLE connection_profiles')
        ..execute('PRAGMA user_version = 4')
        ..close();
      final beforeKey = keys.key;
      final reopened = await EncryptedDatabaseSession.open(
        directory: directory,
        keyStore: keys,
      );
      expect(keys.key, beforeKey);
      for (final table in snapshot.keys) {
        expect(
          reopened.database
              .select('SELECT * FROM $table')
              .map(Map<String, Object?>.from)
              .toList(),
          snapshot[table],
        );
      }
      final profiles = EncryptedConnectionProfileRepository(reopened);
      expect(await profiles.list(), isEmpty);
      expect((await profiles.importUri(_uri)).name, 'Alice');
      await profiles.close();
      await reopened.release();
    },
  );
  for (final version in [1, 2, 3]) {
    test('schema $version migration preserves server credential', () async {
      final servers = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keys,
      );
      final server = await servers.addServer(_draft);
      await servers.close();
      final database = _open(directory, keys)
        ..execute('DROP TABLE connection_profiles')
        ..execute('DROP TABLE managed_connection_operations');
      if (version < 3) {
        database.execute('DROP TABLE managed_connections');
      } else {
        database.execute('ALTER TABLE managed_connections DROP COLUMN visible');
      }
      if (version == 1) database.execute('DROP TABLE ssh_host_keys');
      database
        ..execute('PRAGMA user_version = $version')
        ..close();
      final key = keys.key;
      final reopened = await EncryptedDatabaseSession.open(
        directory: directory,
        keyStore: keys,
      );
      expect(
        reopened.database.select('PRAGMA user_version').single.values.single,
        5,
      );
      expect(
        reopened.database.select('SELECT password FROM servers WHERE id = ?', [
          server.id,
        ]).single['password'],
        _draft.password,
      );
      expect(keys.key, key);
      await reopened.release();
    });
  }
  test(
    'failed v4 migration rolls back and keeps encrypted database intact',
    () async {
      final servers = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keys,
      );
      await servers.addServer(_draft);
      await servers.close();
      _open(directory, keys)
        ..execute('DROP TABLE connection_profiles')
        ..execute('CREATE TABLE connection_profiles (sentinel TEXT)')
        ..execute(
          "INSERT INTO connection_profiles VALUES ('synthetic-preserved')",
        )
        ..execute('PRAGMA user_version = 4')
        ..close();
      final key = keys.key;
      await expectLater(
        EncryptedDatabaseSession.open(directory: directory, keyStore: keys),
        throwsA(isA<EncryptedStorageException>()),
      );
      final checked = _open(directory, keys);
      expect(checked.select('PRAGMA user_version').single.values.single, 4);
      expect(
        checked.select('SELECT * FROM connection_profiles').single['sentinel'],
        'synthetic-preserved',
      );
      expect(
        checked.select('SELECT password FROM servers').single['password'],
        _draft.password,
      );
      expect(keys.key, key);
      checked.close();
    },
  );
  test('unknown schema and missing key refuse without reset', () async {
    final session = await EncryptedDatabaseSession.open(
      directory: directory,
      keyStore: keys,
    );
    final profiles = EncryptedConnectionProfileRepository(session);
    await profiles.importUri(_uri);
    await profiles.close();
    await session.release();
    _open(directory, keys)
      ..execute('PRAGMA user_version = 99')
      ..close();
    final key = keys.key;
    await expectLater(
      EncryptedDatabaseSession.open(directory: directory, keyStore: keys),
      throwsA(isA<EncryptedStorageException>()),
    );
    final checked = _open(directory, keys);
    expect(
      checked
          .select('SELECT count(*) FROM connection_profiles')
          .single
          .values
          .single,
      1,
    );
    checked
      ..execute('PRAGMA user_version = 5')
      ..close();
    keys.key = null;
    await expectLater(
      EncryptedDatabaseSession.open(directory: directory, keyStore: keys),
      throwsA(isA<EncryptedStorageException>()),
    );
    expect(keys.key, isNull);
    keys.key = key;
    final restored = await EncryptedDatabaseSession.open(
      directory: directory,
      keyStore: keys,
    );
    final reader = EncryptedConnectionProfileRepository(restored);
    expect(await reader.list(), hasLength(1));
    await reader.close();
    await restored.release();
  });
  test(
    'profile provider retains and releases existing database session',
    () async {
      final session = await EncryptedDatabaseSession.open(
        directory: directory,
        keyStore: keys,
      );
      final container = ProviderContainer(
        overrides: [
          encryptedDatabaseSessionProvider.overrideWith((ref) async {
            ref.onDispose(() => unawaited(session.release()));
            return session;
          }),
        ],
      );
      final subscription = container.listen(
        connectionProfileRepositoryProvider,
        (_, _) {},
      );
      final repository = await container.read(
        connectionProfileRepositoryProvider.future,
      );
      await repository.importUri(_uri);
      subscription.close();
      await container.pump();
      await container.pump();
      expect(session.ensureOpen, throwsA(isA<EncryptedStorageException>()));
      container.dispose();
    },
  );
}
