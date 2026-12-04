import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:freely/features/servers/data/server_master_key.dart';
import 'package:freely/features/servers/data/server_sqlite_repository.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/domain/server_repository.dart';
import 'package:sqlite3/sqlite3.dart';

class _MemoryKeyStore implements ServerMasterKeyStore {
  String? key;
  bool failRead = false;
  bool failWrite = false;

  @override
  Future<String?> read() async {
    if (failRead) {
      throw StateError('unavailable');
    }
    return key;
  }

  @override
  Future<void> write(String value) async {
    if (failWrite) {
      throw StateError('unavailable');
    }
    key = value;
  }
}

class _BlockingKeyStore extends _MemoryKeyStore {
  final firstWriteStarted = Completer<void>();
  final releaseFirstWrite = Completer<void>();
  int writeCount = 0;

  @override
  Future<void> write(String value) async {
    writeCount++;
    if (writeCount == 1) {
      firstWriteStarted.complete();
      await releaseFirstWrite.future;
    }
    await super.write(value);
  }
}

Database _openDatabase(Directory directory, _MemoryKeyStore keyStore) =>
    sqlite3.open('${directory.path}${Platform.pathSeparator}servers.db')
      ..execute('PRAGMA key = "x\'${keyStore.key}\'"');

const _editDraft = ServerDraft(
  name: '  Updated node  ',
  ip: ' 2001:db8::8 ',
  port: ' 8443 ',
  user: ' updated-operator ',
  authMethod: ServerAuthMethod.password,
  password: '  fake-updated-password\n ',
  sshPrivateKey: 'unused-fake-key',
);

const _storedDraft = ServerDraft(
  name: 'Original node',
  ip: '192.0.2.20',
  port: '22',
  user: 'operator',
  authMethod: ServerAuthMethod.password,
  password: 'fake-original-password',
);

void main() {
  late Directory directory;
  late _MemoryKeyStore keyStore;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('freely-server-test-');
    keyStore = _MemoryKeyStore();
  });

  tearDown(() async {
    if (directory.existsSync()) {
      await directory.delete(recursive: true);
    }
  });

  test(
    'creates encrypted database and reopens server without exposing secret',
    () async {
      final now = DateTime.utc(2026, 9, 30, 12);
      final first = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
        clock: () => now,
      );
      final saved = await first.addServer(
        const ServerDraft(
          name: ' VPN node ',
          ip: '192.0.2.10',
          port: '443',
          user: 'operator',
          authMethod: ServerAuthMethod.password,
          password: 'fake-password-sentinel',
          sshPrivateKey: 'unused-fake-key-sentinel',
        ),
      );
      expect(saved.createdAt, now);
      expect(saved.updatedAt, now);
      expect(saved.name, 'VPN node');
      expect(saved.authMethod.value, 'password');
      await first.close();

      final file = File('${directory.path}${Platform.pathSeparator}servers.db');
      final contents = await file.readAsBytes();
      expect(contents, isNotEmpty);
      expect(
        utf8.decode(contents, allowMalformed: true),
        isNot(contains('SQLite format 3')),
      );
      expect(
        utf8.decode(contents, allowMalformed: true),
        isNot(contains('fake-password-sentinel')),
      );
      expect(
        utf8.decode(contents, allowMalformed: true),
        isNot(contains('VPN node')),
      );

      final reopened = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      final listed = await reopened.listServers();
      expect(listed, hasLength(1));
      expect(listed.single.name, 'VPN node');
      expect(listed.single.port, 443);
      expect(listed.single.createdAt, now);
      expect(listed.single.updatedAt, now);
      expect(
        listed.single.toString(),
        isNot(contains('fake-password-sentinel')),
      );
      await reopened.close();
    },
  );

  test('stores only selected authentication secret', () async {
    final repository = await EncryptedServerRepository.open(
      directory: directory,
      keyStore: keyStore,
    );
    await repository.addServer(
      const ServerDraft(
        name: 'VPN node',
        ip: '2001:db8::1',
        port: '22',
        user: 'operator',
        authMethod: ServerAuthMethod.ssh,
        password: 'unused-fake-password',
        sshPrivateKey: 'fake-private-key',
      ),
    );
    await repository.close();

    final file = File('${directory.path}${Platform.pathSeparator}servers.db');
    final database = sqlite3.open(file.path);
    try {
      database.execute('PRAGMA key = "x\'${keyStore.key}\'"');
      final row = database
          .select(
            'SELECT auth_method, password, ssh_private_key, created_at, '
            'updated_at FROM servers',
          )
          .single;
      expect(row['auth_method'], 'ssh');
      expect(row['password'], isNull);
      expect(row['ssh_private_key'], 'fake-private-key');
      expect(row['created_at'], row['updated_at']);
    } finally {
      database.close();
    }
  });

  for (final method in ServerAuthMethod.values) {
    test(
      'reads only the saved ${method.name} secret with exact bytes',
      () async {
        final repository = await EncryptedServerRepository.open(
          directory: directory,
          keyStore: keyStore,
        );
        final saved = await repository.addServer(
          ServerDraft(
            name: 'Original node',
            ip: '192.0.2.30',
            port: '22',
            user: 'operator',
            authMethod: method,
            password: '  fake-password\n ',
            sshPrivateKey: '  fake-private-key\nsecond-line\n ',
          ),
        );
        final draft = await repository.readServerDraft(saved.id);
        expect(draft.name, saved.name);
        expect(draft.ip, saved.ip);
        expect(draft.port, '${saved.port}');
        expect(draft.user, saved.user);
        expect(draft.authMethod, method);
        expect(
          draft.password,
          method == ServerAuthMethod.password ? '  fake-password\n ' : null,
        );
        expect(
          draft.sshPrivateKey,
          method == ServerAuthMethod.ssh
              ? '  fake-private-key\nsecond-line\n '
              : null,
        );
        await repository.close();
      },
    );
  }

  test(
    'updates one encrypted record and preserves identity and ordering',
    () async {
      var now = DateTime.utc(2026, 10);
      final repository = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
        clock: () => now,
      );
      final first = await repository.addServer(_storedDraft);
      now = DateTime.utc(2026, 10, 2);
      final second = await repository.addServer(_storedDraft);
      now = DateTime(2026, 10, 3, 12);
      final updated = await repository.updateServer(first.id, _editDraft);
      expect(updated.id, first.id);
      expect(updated.createdAt, first.createdAt);
      expect(updated.updatedAt, now.toUtc());
      expect(updated.updatedAt.isUtc, isTrue);
      expect(updated.name, 'Updated node');
      expect(updated.ip, '2001:db8::8');
      expect(updated.port, 8443);
      expect(updated.user, 'updated-operator');
      expect(updated.authMethod, ServerAuthMethod.password);
      final listed = await repository.listServers();
      expect(listed.map((server) => server.id), [second.id, first.id]);
      expect(listed.first.updatedAt, second.updatedAt);
      final originalKey = keyStore.key;
      await repository.close();

      final file = File('${directory.path}${Platform.pathSeparator}servers.db');
      final contents = utf8.decode(
        await file.readAsBytes(),
        allowMalformed: true,
      );
      expect(contents, isNot(contains('fake-updated-password')));
      expect(contents, isNot(contains('Updated node')));
      final database = _openDatabase(directory, keyStore);
      try {
        final row = database.select('SELECT * FROM servers WHERE id = ?', [
          first.id,
        ]).single;
        expect(row['password'], _editDraft.password);
        expect(row['ssh_private_key'], isNull);
        expect(database.select('PRAGMA user_version').single.values.single, 5);
      } finally {
        database.close();
      }
      final reopened = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      final restored = await reopened.listServers();
      expect(restored.map((server) => server.id), [second.id, first.id]);
      expect(restored.last.createdAt, first.createdAt);
      expect(restored.last.updatedAt, updated.updatedAt);
      expect(
        (await reopened.readServerDraft(first.id)).password,
        _editDraft.password,
      );
      expect(keyStore.key, originalKey);
      await reopened.close();
    },
  );

  test('updates auth both ways and discards the inactive secret', () async {
    final repository = await EncryptedServerRepository.open(
      directory: directory,
      keyStore: keyStore,
    );
    final saved = await repository.addServer(_editDraft);
    final ssh = await repository.updateServer(
      saved.id,
      const ServerDraft(
        name: 'SSH node',
        ip: '192.0.2.31',
        port: '22',
        user: 'operator',
        authMethod: ServerAuthMethod.ssh,
        password: 'unused-fake-password',
        sshPrivateKey: '  fake-ssh-key\nsecond-line\n ',
      ),
    );
    expect(ssh.authMethod, ServerAuthMethod.ssh);
    final sshDraft = await repository.readServerDraft(saved.id);
    expect(sshDraft.password, isNull);
    expect(sshDraft.sshPrivateKey, '  fake-ssh-key\nsecond-line\n ');
    final database = _openDatabase(directory, keyStore);
    try {
      final row = database.select('SELECT * FROM servers').single;
      expect(row['password'], isNull);
      expect(row['ssh_private_key'], sshDraft.sshPrivateKey);
    } finally {
      database.close();
    }
    await repository.updateServer(saved.id, _editDraft);
    final passwordDraft = await repository.readServerDraft(saved.id);
    expect(passwordDraft.password, _editDraft.password);
    expect(passwordDraft.sshPrivateKey, isNull);
    await repository.close();
    final reopened = await EncryptedServerRepository.open(
      directory: directory,
      keyStore: keyStore,
    );
    final restored = await reopened.readServerDraft(saved.id);
    expect(restored.authMethod, ServerAuthMethod.password);
    expect(restored.password, _editDraft.password);
    expect(restored.sshPrivateKey, isNull);
    await reopened.close();
  });

  test('invalid update preserves every field and secret', () async {
    final repository = await EncryptedServerRepository.open(
      directory: directory,
      keyStore: keyStore,
    );
    final saved = await repository.addServer(_editDraft);
    await expectLater(
      repository.updateServer(
        saved.id,
        const ServerDraft(
          name: '',
          ip: 'invalid',
          port: '0',
          user: '',
          authMethod: ServerAuthMethod.ssh,
          password: 'unused-secret',
        ),
      ),
      throwsA(
        isA<ServerValidationException>().having(
          (error) => error.errors,
          'errors',
          {
            ServerField.name: ServerValidationCode.nameRequired,
            ServerField.ip: ServerValidationCode.invalidIp,
            ServerField.port: ServerValidationCode.invalidPort,
            ServerField.user: ServerValidationCode.userRequired,
            ServerField.sshPrivateKey:
                ServerValidationCode.sshPrivateKeyRequired,
          },
        ),
      ),
    );
    final retained = (await repository.listServers()).single;
    expect(retained.name, saved.name);
    expect(retained.ip, saved.ip);
    expect(retained.port, saved.port);
    expect(retained.user, saved.user);
    expect(retained.authMethod, saved.authMethod);
    expect(
      retained.createdAt.millisecondsSinceEpoch,
      saved.createdAt.millisecondsSinceEpoch,
    );
    expect(
      retained.updatedAt.millisecondsSinceEpoch,
      saved.updatedAt.millisecondsSinceEpoch,
    );
    expect(
      (await repository.readServerDraft(saved.id)).password,
      _editDraft.password,
    );
    await repository.close();
  });

  test(
    'missing IDs are safe failures and never create a replacement',
    () async {
      final repository = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      final saved = await repository.addServer(_editDraft);
      await expectLater(
        repository.readServerDraft(saved.id + 99),
        throwsA(isA<ServerNotFoundException>()),
      );
      await expectLater(
        repository.updateServer(saved.id + 99, _editDraft),
        throwsA(isA<ServerNotFoundException>()),
      );
      await expectLater(
        repository.deleteServer(saved.id + 99),
        throwsA(isA<ServerNotFoundException>()),
      );
      final retained = (await repository.listServers()).single;
      expect(retained.id, saved.id);
      expect(
        retained.updatedAt.millisecondsSinceEpoch,
        saved.updatedAt.millisecondsSinceEpoch,
      );
      await repository.deleteServer(saved.id);
      await expectLater(
        repository.updateServer(saved.id, _editDraft),
        throwsA(isA<ServerNotFoundException>()),
      );
      expect(await repository.listServers(), isEmpty);
      expect(
        const ServerNotFoundException().toString(),
        'ServerNotFoundException',
      );
      await repository.close();
    },
  );

  test('delete persists only the selected record and keeps the key', () async {
    final repository = await EncryptedServerRepository.open(
      directory: directory,
      keyStore: keyStore,
    );
    final first = await repository.addServer(_editDraft);
    final second = await repository.addServer(_editDraft);
    final originalKey = keyStore.key;
    await repository.deleteServer(first.id);
    final retained = (await repository.listServers()).single;
    expect(retained.id, second.id);
    expect(
      retained.createdAt.millisecondsSinceEpoch,
      second.createdAt.millisecondsSinceEpoch,
    );
    expect(
      retained.updatedAt.millisecondsSinceEpoch,
      second.updatedAt.millisecondsSinceEpoch,
    );
    await repository.close();
    final reopened = await EncryptedServerRepository.open(
      directory: directory,
      keyStore: keyStore,
    );
    expect((await reopened.listServers()).single.id, second.id);
    await expectLater(
      reopened.readServerDraft(first.id),
      throwsA(isA<ServerNotFoundException>()),
    );
    await reopened.deleteServer(second.id);
    await reopened.close();
    final empty = await EncryptedServerRepository.open(
      directory: directory,
      keyStore: keyStore,
    );
    expect(await empty.listServers(), isEmpty);
    expect(keyStore.key, originalKey);
    await empty.close();
  });

  test(
    'failed update and delete roll back without leaking database errors',
    () async {
      final first = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      final saved = await first.addServer(_storedDraft);
      await first.close();
      _openDatabase(directory, keyStore)
        ..execute(
          'CREATE TRIGGER reject_update AFTER UPDATE ON servers '
          "BEGIN SELECT RAISE(ABORT, 'fake-secret-sentinel'); END",
        )
        ..execute(
          'CREATE TRIGGER reject_delete BEFORE DELETE ON servers '
          "BEGIN SELECT RAISE(ABORT, 'fake-secret-sentinel'); END",
        )
        ..close();
      final repository = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      for (final operation in [
        () => repository.updateServer(saved.id, _editDraft),
        () => repository.deleteServer(saved.id),
      ]) {
        await expectLater(
          operation(),
          throwsA(
            isA<ServerStorageException>().having(
              (error) => error.toString(),
              'safe error',
              isNot(contains('fake-secret-sentinel')),
            ),
          ),
        );
        final retained = (await repository.listServers()).single;
        expect(retained.id, saved.id);
        expect(retained.name, saved.name);
        expect(retained.ip, saved.ip);
        expect(retained.port, saved.port);
        expect(retained.user, saved.user);
        expect(
          retained.updatedAt.millisecondsSinceEpoch,
          saved.updatedAt.millisecondsSinceEpoch,
        );
        expect(
          (await repository.readServerDraft(saved.id)).password,
          _storedDraft.password,
        );
      }
      await repository.close();
      for (final operation in [
        () => repository.readServerDraft(saved.id),
        () => repository.updateServer(saved.id, _editDraft),
        () => repository.deleteServer(saved.id),
      ]) {
        await expectLater(operation(), throwsA(isA<ServerStorageException>()));
      }
    },
  );

  test('missing key refuses existing database without replacing it', () async {
    final repository = await EncryptedServerRepository.open(
      directory: directory,
      keyStore: keyStore,
    );
    await repository.close();
    final file = File('${directory.path}${Platform.pathSeparator}servers.db');
    final before = await file.readAsBytes();
    keyStore.key = null;

    await expectLater(
      EncryptedServerRepository.open(directory: directory, keyStore: keyStore),
      throwsA(isA<ServerStorageException>()),
    );
    expect(await file.readAsBytes(), before);
    expect(keyStore.key, isNull);
  });

  test(
    'wrong and malformed keys fail closed without modifying database',
    () async {
      final repository = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      await repository.close();
      final file = File('${directory.path}${Platform.pathSeparator}servers.db');
      final before = await file.readAsBytes();
      for (final badKey in ['not-a-key', '0' * 64]) {
        keyStore.key = badKey;
        await expectLater(
          EncryptedServerRepository.open(
            directory: directory,
            keyStore: keyStore,
          ),
          throwsA(isA<ServerStorageException>()),
        );
        expect(await file.readAsBytes(), before);
        expect(keyStore.key, badKey);
      }
    },
  );

  test('plaintext SQLite file is rejected and preserved', () async {
    final file = File('${directory.path}${Platform.pathSeparator}servers.db');
    sqlite3.open(file.path)
      ..execute('CREATE TABLE sentinel (value TEXT)')
      ..close();
    final before = file.readAsBytesSync();
    keyStore.key = '1' * 64;

    await expectLater(
      EncryptedServerRepository.open(directory: directory, keyStore: keyStore),
      throwsA(isA<ServerStorageException>()),
    );
    expect(file.readAsBytesSync(), before);
  });

  test('unavailable key store does not create database', () async {
    final file = File('${directory.path}${Platform.pathSeparator}servers.db');
    keyStore.failRead = true;
    await expectLater(
      EncryptedServerRepository.open(directory: directory, keyStore: keyStore),
      throwsA(isA<ServerStorageException>()),
    );
    expect(file.existsSync(), isFalse);
    keyStore
      ..failRead = false
      ..failWrite = true;
    await expectLater(
      EncryptedServerRepository.open(directory: directory, keyStore: keyStore),
      throwsA(isA<ServerStorageException>()),
    );
    expect(file.existsSync(), isFalse);
    keyStore.failWrite = false;
    final recovered = await EncryptedServerRepository.open(
      directory: directory,
      keyStore: keyStore,
    );
    expect(await recovered.listServers(), isEmpty);
    await recovered.close();
  });

  test(
    'concurrent first opens create one key and share the database',
    () async {
      final blockingStore = _BlockingKeyStore();
      final firstOpen = EncryptedServerRepository.open(
        directory: directory,
        keyStore: blockingStore,
      );
      await blockingStore.firstWriteStarted.future;
      final secondOpen = EncryptedServerRepository.open(
        directory: directory,
        keyStore: blockingStore,
      );
      blockingStore.releaseFirstWrite.complete();
      final first = await firstOpen;
      final second = await secondOpen;
      expect(blockingStore.writeCount, 1);
      expect(
        blockingStore.key != null &&
            RegExp(r'^[0-9a-f]{64}$').hasMatch(blockingStore.key!),
        isTrue,
      );
      await first.addServer(
        const ServerDraft(
          name: 'VPN node',
          ip: '192.0.2.10',
          port: '443',
          user: 'operator',
          authMethod: ServerAuthMethod.password,
          password: 'fake-password',
        ),
      );
      expect(await second.listServers(), hasLength(1));
      await first.close();
      await second.close();
    },
  );

  test(
    'rejects invalid input without writing secrets or details to error',
    () async {
      final repository = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      await expectLater(
        repository.addServer(
          const ServerDraft(
            name: 'VPN node',
            ip: 'invalid',
            port: '443',
            user: 'operator',
            authMethod: ServerAuthMethod.password,
            password: 'fake-password-sentinel',
          ),
        ),
        throwsA(
          isA<ServerValidationException>().having(
            (error) => error.errors,
            'errors',
            {ServerField.ip: ServerValidationCode.invalidIp},
          ),
        ),
      );
      expect(await repository.listServers(), isEmpty);
      expect(
        const ServerStorageException().toString(),
        isNot(contains('fake-password-sentinel')),
      );
      await repository.close();
    },
  );

  ServerHostKey hostKey(Server server, int byte) => ServerHostKey(
    endpoint: ServerEndpoint(ip: server.ip, port: server.port),
    type: 'ssh-ed25519',
    fingerprint:
        'SHA256:${base64.encode(List.filled(32, byte)).replaceAll('=', '')}',
  );

  test('v1 migration preserves every stored field and master key', () async {
    final original = await EncryptedServerRepository.open(
      directory: directory,
      keyStore: keyStore,
    );
    final first = await original.addServer(_storedDraft);
    await original.addServer(
      const ServerDraft(
        name: 'Synthetic SSH',
        ip: '2001:db8::2',
        port: '2022',
        user: 'operator',
        authMethod: ServerAuthMethod.ssh,
        sshPrivateKey: ' synthetic-test-key\n exact bytes ',
      ),
    );
    await original.close();
    final before = _openDatabase(directory, keyStore);
    final rows = before
        .select('SELECT * FROM servers ORDER BY id')
        .map(Map.of)
        .toList();
    before
      ..execute('DROP TABLE managed_connection_operations')
      ..execute('DROP TABLE managed_connections')
      ..execute('DROP TABLE connection_profiles')
      ..execute('DROP TABLE ssh_host_keys')
      ..execute('PRAGMA user_version = 1')
      ..close();
    final originalKey = keyStore.key;
    final migrated = await EncryptedServerRepository.open(
      directory: directory,
      keyStore: keyStore,
    );
    expect(await migrated.readHostKey(hostKey(first, 0).endpoint), isNull);
    expect(
      (await migrated.readServerDraft(first.id)).password,
      _storedDraft.password,
    );
    await migrated.close();
    final after = _openDatabase(directory, keyStore);
    expect(
      after.select('SELECT * FROM servers ORDER BY id').map(Map.of).toList(),
      rows,
    );
    expect(after.select('PRAGMA user_version').single.values.single, 5);
    expect(keyStore.key, originalKey);
    after.close();
  });

  test(
    'same-clock updates invalidate credential and trust revisions',
    () async {
      var now = DateTime.utc(2026, 10, 1, 12);
      final repository = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
        clock: () => now,
      );
      final original = await repository.addServer(_storedDraft);
      const changed = ServerDraft(
        name: 'Original node',
        ip: '192.0.2.20',
        port: '22',
        user: 'changed-operator',
        authMethod: ServerAuthMethod.password,
        password: 'synthetic-changed-password',
      );
      final updated = await repository.updateServer(original.id, changed);
      expect(
        updated.updatedAt.millisecondsSinceEpoch,
        original.updatedAt.millisecondsSinceEpoch + 1,
      );
      expect(updated.updatedAt.isUtc, isTrue);
      expect(updated.createdAt, original.createdAt);
      await expectLater(
        repository.readServerDraft(
          original.id,
          expectedUpdatedAt: original.updatedAt,
        ),
        throwsA(isA<ServerRecordChangedException>()),
      );
      await expectLater(
        repository.trustHostKey(
          serverId: original.id,
          expectedUpdatedAt: original.updatedAt,
          hostKey: hostKey(original, 0),
        ),
        throwsA(isA<ServerRecordChangedException>()),
      );
      expect(
        await repository.readHostKey(hostKey(original, 0).endpoint),
        isNull,
      );
      now = now.subtract(const Duration(days: 1));
      final next = await repository.updateServer(original.id, _storedDraft);
      expect(
        next.updatedAt.millisecondsSinceEpoch,
        updated.updatedAt.millisecondsSinceEpoch + 1,
      );
      expect(next.createdAt, original.createdAt);
      await expectLater(
        repository.readServerDraft(
          next.id,
          expectedUpdatedAt: updated.updatedAt,
        ),
        throwsA(isA<ServerRecordChangedException>()),
      );
      await expectLater(
        repository.trustHostKey(
          serverId: next.id,
          expectedUpdatedAt: updated.updatedAt,
          hostKey: hostKey(next, 0),
        ),
        throwsA(isA<ServerRecordChangedException>()),
      );
      expect(
        (await repository.readServerDraft(
          next.id,
          expectedUpdatedAt: next.updatedAt,
        )).password,
        _storedDraft.password,
      );
      await repository.trustHostKey(
        serverId: next.id,
        expectedUpdatedAt: next.updatedAt,
        hostKey: hostKey(next, 0),
      );
      await repository.close();
      final reopened = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      expect((await reopened.listServers()).single.updatedAt, next.updatedAt);
      await reopened.close();
    },
  );

  for (final malformed in [
    (name: 'type', from: 'id INTEGER PRIMARY KEY', to: 'id TEXT PRIMARY KEY'),
    (name: 'primary key', from: 'id INTEGER PRIMARY KEY', to: 'id INTEGER'),
    (
      name: 'type token boundary',
      from: 'id INTEGER PRIMARY KEY',
      to: 'id INTEGERPRIMARYKEY',
    ),
    (name: 'not null', from: 'name TEXT NOT NULL', to: 'name TEXT'),
    (
      name: 'port check',
      from: 'CHECK (port BETWEEN 1 AND 65535)',
      to: 'CHECK (port BETWEEN 1 AND 65535 OR 1)',
    ),
    (
      name: 'auth check',
      from: "CHECK (auth_method IN ('password', 'ssh'))",
      to: "CHECK (auth_method IN ('password', 'ssh') OR 1)",
    ),
    (name: 'selected secret check', from: 'CHECK (\n', to: 'CHECK (1 OR\n'),
    (name: 'quoted literal whitespace', from: "'password'", to: "'pass word'"),
  ]) {
    test('refuses malformed v1 ${malformed.name} without mutation', () async {
      final repository = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      await repository.addServer(_storedDraft);
      await repository.close();
      final database = _openDatabase(directory, keyStore);
      final schema =
          database
                  .select(
                    'SELECT sql FROM sqlite_master '
                    "WHERE type = 'table' AND name = 'servers'",
                  )
                  .single['sql']!
              as String;
      final changedSchema = schema.replaceAll(malformed.from, malformed.to);
      expect(changedSchema, isNot(schema));
      final rows = database
          .select('SELECT * FROM servers')
          .map(Map.of)
          .toList();
      database
        ..execute('DROP TABLE servers')
        ..execute(changedSchema)
        ..execute('PRAGMA ignore_check_constraints = ON');
      for (final row in rows) {
        database.execute(
          'INSERT INTO servers VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [
            row['id'],
            row['name'],
            row['ip'],
            row['port'],
            row['user'],
            row['auth_method'],
            row['password'],
            row['ssh_private_key'],
            row['created_at'],
            row['updated_at'],
          ],
        );
      }
      final retained = database
          .select('SELECT * FROM servers')
          .map(Map.of)
          .toList();
      database
        ..execute('PRAGMA ignore_check_constraints = OFF')
        ..execute('DROP TABLE ssh_host_keys')
        ..execute('PRAGMA user_version = 1')
        ..close();
      final originalKey = keyStore.key;
      final file = File('${directory.path}${Platform.pathSeparator}servers.db');
      final originalBytes = file.readAsBytesSync();
      await expectLater(
        EncryptedServerRepository.open(
          directory: directory,
          keyStore: keyStore,
        ),
        throwsA(isA<ServerStorageException>()),
      );
      expect(file.readAsBytesSync(), originalBytes);
      final checked = _openDatabase(directory, keyStore);
      expect(checked.select('PRAGMA user_version').single.values.single, 1);
      expect(
        checked.select('SELECT * FROM servers').map(Map.of).toList(),
        retained,
      );
      expect(
        checked.select(
          "SELECT name FROM sqlite_master WHERE name = 'ssh_host_keys'",
        ),
        isEmpty,
      );
      expect(keyStore.key, originalKey);
      checked.close();
    });
  }

  test('migration failure rolls back version without losing records', () async {
    final repository = await EncryptedServerRepository.open(
      directory: directory,
      keyStore: keyStore,
    );
    await repository.addServer(_storedDraft);
    await repository.close();
    final database = _openDatabase(directory, keyStore);
    final originalRows = database
        .select('SELECT * FROM servers')
        .map(Map.of)
        .toList();
    database
      ..execute('DROP TABLE ssh_host_keys')
      ..execute('CREATE TABLE ssh_host_keys (unexpected INTEGER)')
      ..execute('PRAGMA user_version = 1')
      ..close();
    final originalKey = keyStore.key;
    await expectLater(
      EncryptedServerRepository.open(directory: directory, keyStore: keyStore),
      throwsA(isA<ServerStorageException>()),
    );
    final checked = _openDatabase(directory, keyStore);
    expect(checked.select('PRAGMA user_version').single.values.single, 1);
    expect(
      checked.select('SELECT * FROM servers').map(Map.of).toList(),
      originalRows,
    );
    expect(keyStore.key, originalKey);
    checked.close();
  });

  for (final version in [1, 99]) {
    test(
      'refuses malformed old or future schema $version without reset',
      () async {
        final repository = await EncryptedServerRepository.open(
          directory: directory,
          keyStore: keyStore,
        );
        await repository.addServer(_storedDraft);
        await repository.close();
        final database = _openDatabase(directory, keyStore);
        if (version == 1) {
          database
            ..execute('DROP TABLE servers')
            ..execute('CREATE TABLE servers (id INTEGER)');
        }
        database
          ..execute('PRAGMA user_version = $version')
          ..close();
        final file = File(
          '${directory.path}${Platform.pathSeparator}servers.db',
        );
        final bytes = file.readAsBytesSync();
        final originalKey = keyStore.key;
        await expectLater(
          EncryptedServerRepository.open(
            directory: directory,
            keyStore: keyStore,
          ),
          throwsA(isA<ServerStorageException>()),
        );
        expect(file.readAsBytesSync(), bytes);
        expect(keyStore.key, originalKey);
      },
    );
  }

  test(
    'trust is persistent endpoint-scoped and does not change server timestamps',
    () async {
      final repository = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      final server = await repository.addServer(_storedDraft);
      final key = hostKey(server, 0);
      await repository.trustHostKey(
        serverId: server.id,
        expectedUpdatedAt: server.updatedAt,
        hostKey: key,
      );
      await repository.trustHostKey(
        serverId: server.id,
        expectedUpdatedAt: server.updatedAt,
        hostKey: key,
      );
      expect(
        (await repository.listServers())
            .single
            .updatedAt
            .millisecondsSinceEpoch,
        server.updatedAt.millisecondsSinceEpoch,
      );
      await repository.close();
      final reopened = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      expect((await reopened.readHostKey(key.endpoint))!.matches(key), isTrue);
      await reopened.deleteServer(server.id);
      expect((await reopened.readHostKey(key.endpoint))!.matches(key), isTrue);
      await expectLater(
        reopened.trustHostKey(
          serverId: server.id,
          expectedUpdatedAt: server.updatedAt,
          hostKey: key,
        ),
        throwsA(isA<ServerNotFoundException>()),
      );
      await reopened.close();
    },
  );

  test(
    'revision guards secret reads and trust without overwriting a pin',
    () async {
      var now = DateTime.utc(2026, 10);
      final repository = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
        clock: () => now,
      );
      final server = await repository.addServer(_storedDraft);
      final key = hostKey(server, 0);
      expect(
        (await repository.readServerDraft(
          server.id,
          expectedUpdatedAt: server.updatedAt,
        )).password,
        _storedDraft.password,
      );
      await repository.trustHostKey(
        serverId: server.id,
        expectedUpdatedAt: server.updatedAt,
        hostKey: key,
      );
      await expectLater(
        repository.trustHostKey(
          serverId: server.id,
          expectedUpdatedAt: server.updatedAt,
          hostKey: hostKey(server, 1),
        ),
        throwsA(isA<ServerHostKeyMismatchException>()),
      );
      now = DateTime.utc(2026, 10, 2);
      await repository.updateServer(server.id, _editDraft);
      await expectLater(
        repository.readServerDraft(
          server.id,
          expectedUpdatedAt: server.updatedAt,
        ),
        throwsA(isA<ServerRecordChangedException>()),
      );
      await expectLater(
        repository.trustHostKey(
          serverId: server.id,
          expectedUpdatedAt: server.updatedAt,
          hostKey: hostKey(server, 2),
        ),
        throwsA(isA<ServerRecordChangedException>()),
      );
      expect(
        (await repository.readHostKey(key.endpoint))!.matches(key),
        isTrue,
      );
      expect(
        await repository.readHostKey(
          ServerEndpoint(ip: '2001:db8::8', port: 8443),
        ),
        isNull,
      );
      await repository.close();
    },
  );

  for (final change in [
    'none',
    'missing',
    'type',
    'fingerprint',
    'endpoint',
    'revision',
    'deleted',
  ]) {
    test('replacement checks old pin and record atomically $change', () async {
      final repository = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      final server = await repository.addServer(_storedDraft);
      final original = hostKey(server, 0);
      final candidate = hostKey(server, 1);
      if (change != 'missing') {
        await repository.trustHostKey(
          serverId: server.id,
          expectedUpdatedAt: server.updatedAt,
          hostKey: original,
        );
      }
      if (change == 'revision') {
        await repository.updateServer(server.id, _storedDraft);
      }
      if (change == 'deleted') await repository.deleteServer(server.id);
      final expected = change == 'type'
          ? ServerHostKey(
              endpoint: original.endpoint,
              type: 'ssh-rsa',
              fingerprint: original.fingerprint,
            )
          : change == 'fingerprint'
          ? hostKey(server, 2)
          : original;
      final next = change == 'endpoint'
          ? ServerHostKey(
              endpoint: ServerEndpoint(ip: '192.0.2.99', port: 4444),
              type: candidate.type,
              fingerprint: candidate.fingerprint,
            )
          : candidate;
      final operation = repository.replaceHostKey(
        serverId: server.id,
        expectedUpdatedAt: server.updatedAt,
        expectedHostKey: expected,
        hostKey: next,
      );
      if (change == 'none') {
        await operation;
        expect(
          (await repository.readHostKey(original.endpoint))!.matches(candidate),
          isTrue,
        );
        expect(
          (await repository.listServers())
              .single
              .updatedAt
              .millisecondsSinceEpoch,
          server.updatedAt.millisecondsSinceEpoch,
        );
      } else {
        await expectLater(
          operation,
          throwsA(
            change == 'deleted'
                ? isA<ServerNotFoundException>()
                : change == 'endpoint' || change == 'revision'
                ? isA<ServerRecordChangedException>()
                : isA<ServerHostKeyMismatchException>(),
          ),
        );
        final remaining = await repository.readHostKey(original.endpoint);
        expect(
          remaining?.fingerprint,
          change == 'missing' ? null : original.fingerprint,
        );
      }
      await repository.close();
    });
  }
  test(
    'second record sharing endpoint cannot overwrite a replaced old pin',
    () async {
      final first = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      final one = await first.addServer(_storedDraft);
      final two = await first.addServer(_storedDraft);
      final second = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      final original = hostKey(one, 0);
      final candidate = hostKey(one, 1);
      await first.trustHostKey(
        serverId: one.id,
        expectedUpdatedAt: one.updatedAt,
        hostKey: original,
      );
      await first.replaceHostKey(
        serverId: one.id,
        expectedUpdatedAt: one.updatedAt,
        expectedHostKey: original,
        hostKey: candidate,
      );
      await expectLater(
        second.replaceHostKey(
          serverId: two.id,
          expectedUpdatedAt: two.updatedAt,
          expectedHostKey: original,
          hostKey: hostKey(two, 2),
        ),
        throwsA(isA<ServerHostKeyMismatchException>()),
      );
      expect(
        (await second.readHostKey(original.endpoint))!.fingerprint,
        candidate.fingerprint,
      );
      await first.close();
      await second.close();
    },
  );

  test(
    'concurrent conflicting first trust never replaces the accepted key',
    () async {
      final first = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      final server = await first.addServer(_storedDraft);
      final second = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      final key = hostKey(server, 0);
      await first.trustHostKey(
        serverId: server.id,
        expectedUpdatedAt: server.updatedAt,
        hostKey: key,
      );
      await expectLater(
        second.trustHostKey(
          serverId: server.id,
          expectedUpdatedAt: server.updatedAt,
          hostKey: hostKey(server, 1),
        ),
        throwsA(isA<ServerHostKeyMismatchException>()),
      );
      expect((await second.readHostKey(key.endpoint))!.matches(key), isTrue);
      await first.close();
      await second.close();
    },
  );

  test(
    'equivalent IPv6 representations share persisted endpoint trust',
    () async {
      final repository = await EncryptedServerRepository.open(
        directory: directory,
        keyStore: keyStore,
      );
      final server = await repository.addServer(
        const ServerDraft(
          name: 'IPv6 synthetic',
          ip: '2001:0DB8:0:0:0:0:0:000A',
          port: '22',
          user: 'operator',
          authMethod: ServerAuthMethod.password,
          password: 'fake-password',
        ),
      );
      final key = hostKey(server, 0);
      await repository.trustHostKey(
        serverId: server.id,
        expectedUpdatedAt: server.updatedAt,
        hostKey: key,
      );
      final equivalent = await repository.readHostKey(
        ServerEndpoint(ip: '2001:db8::a', port: 22),
      );
      expect(equivalent!.matches(key), isTrue);
      await repository.close();
    },
  );
}
