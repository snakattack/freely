import 'dart:io';

import 'package:freely/core/storage/encrypted_database_session.dart';
import 'package:freely/features/servers/data/server_master_key.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/domain/server_repository.dart';
import 'package:sqlite3/sqlite3.dart';

class EncryptedServerRepository implements ServerRepository {
  new fromSession(
    EncryptedDatabaseSession session, {
    DateTime Function()? clock,
  }) : _session = session,
       _clock = clock ?? DateTime.now {
    session.retain();
  }

  final EncryptedDatabaseSession _session;
  final DateTime Function() _clock;
  bool _closed = false;
  Database get _database => _session.database;

  static Future<EncryptedServerRepository> open({
    ServerMasterKeyStore? keyStore,
    Directory? directory,
    DateTime Function()? clock,
  }) async {
    final EncryptedDatabaseSession session;
    try {
      session = await EncryptedDatabaseSession.open(
        keyStore: keyStore,
        directory: directory,
      );
    } on Object {
      throw const ServerStorageException();
    }

    final repository = EncryptedServerRepository.fromSession(
      session,
      clock: clock,
    );
    await session.release();
    return repository;
  }

  @override
  Future<List<Server>> listServers() async {
    _ensureOpen();
    try {
      final rows = _database.select(
        'SELECT id, name, ip, port, user, auth_method, created_at, updated_at '
        'FROM servers ORDER BY created_at DESC, id DESC',
      );
      return rows.map(_serverFromRow).toList(growable: false);
    } on Object {
      throw const ServerStorageException();
    }
  }

  @override
  Future<Server> addServer(ServerDraft draft) async {
    _ensureOpen();
    final errors = draft.validate();
    if (errors.isNotEmpty) {
      throw ServerValidationException(errors);
    }
    final now = _clock().toUtc();
    final moment = now.millisecondsSinceEpoch;
    final password = draft.authMethod == ServerAuthMethod.password
        ? draft.password
        : null;
    final sshPrivateKey = draft.authMethod == ServerAuthMethod.ssh
        ? draft.sshPrivateKey
        : null;
    try {
      _database.execute('BEGIN IMMEDIATE');
      try {
        _database.execute(
          'INSERT INTO servers '
          '(name, ip, port, user, auth_method, password, ssh_private_key, '
          'created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [
            draft.name.trim(),
            draft.ip.trim(),
            int.parse(draft.port.trim()),
            draft.user.trim(),
            draft.authMethod.value,
            password,
            sshPrivateKey,
            moment,
            moment,
          ],
        );
        final id =
            _database.select('SELECT last_insert_rowid() AS id').single['id']!
                as int;
        _database.execute('COMMIT');
        return Server(
          id: id,
          name: draft.name.trim(),
          ip: draft.ip.trim(),
          port: int.parse(draft.port.trim()),
          user: draft.user.trim(),
          authMethod: draft.authMethod,
          createdAt: now,
          updatedAt: now,
        );
      } on Object {
        _database.execute('ROLLBACK');
        rethrow;
      }
    } on Object {
      throw const ServerStorageException();
    }
  }

  @override
  Future<ServerDraft> readServerDraft(
    int id, {
    DateTime? expectedUpdatedAt,
  }) async {
    _ensureOpen();
    try {
      final rows = _database.select(
        'SELECT name, ip, port, user, auth_method, password, ssh_private_key, '
        'updated_at '
        'FROM servers WHERE id = ?',
        [id],
      );
      if (rows.isEmpty) throw const ServerNotFoundException();
      final row = rows.single;
      if (expectedUpdatedAt != null &&
          row['updated_at'] !=
              expectedUpdatedAt.toUtc().millisecondsSinceEpoch) {
        throw const ServerRecordChangedException();
      }
      final method = ServerAuthMethod.fromValue(row['auth_method']! as String);
      return ServerDraft(
        name: row['name']! as String,
        ip: row['ip']! as String,
        port: '${row['port']}',
        user: row['user']! as String,
        authMethod: method,
        password: method == ServerAuthMethod.password
            ? row['password']! as String
            : null,
        sshPrivateKey: method == ServerAuthMethod.ssh
            ? row['ssh_private_key']! as String
            : null,
      );
    } on ServerNotFoundException {
      rethrow;
    } on ServerRecordChangedException {
      rethrow;
    } on Object {
      throw const ServerStorageException();
    }
  }

  @override
  Future<ServerHostKey?> readHostKey(ServerEndpoint endpoint) async {
    _ensureOpen();
    try {
      return _readHostKey(endpoint);
    } on Object {
      throw const ServerStorageException();
    }
  }

  ServerHostKey? _readHostKey(ServerEndpoint endpoint) {
    final rows = _database.select(
      'SELECT key_type, fingerprint FROM ssh_host_keys '
      'WHERE ip = ? AND port = ?',
      [endpoint.ip, endpoint.port],
    );
    if (rows.isEmpty) return null;
    return ServerHostKey(
      endpoint: endpoint,
      type: rows.single['key_type']! as String,
      fingerprint: rows.single['fingerprint']! as String,
    );
  }

  @override
  Future<void> trustHostKey({
    required int serverId,
    required DateTime expectedUpdatedAt,
    required ServerHostKey hostKey,
  }) async {
    _ensureOpen();
    try {
      _database.execute('BEGIN IMMEDIATE');
      try {
        final rows = _database.select(
          'SELECT ip, port, updated_at FROM servers WHERE id = ?',
          [serverId],
        );
        if (rows.isEmpty) throw const ServerNotFoundException();
        final row = rows.single;
        final endpoint = ServerEndpoint(
          ip: row['ip']! as String,
          port: row['port']! as int,
        );
        if (!endpoint.matches(hostKey.endpoint) ||
            row['updated_at'] !=
                expectedUpdatedAt.toUtc().millisecondsSinceEpoch) {
          throw const ServerRecordChangedException();
        }
        final existing = _readHostKey(endpoint);
        if (existing != null &&
            (!existing.matches(hostKey) || existing.type != hostKey.type)) {
          throw const ServerHostKeyMismatchException();
        }
        if (existing == null) {
          _database.execute(
            'INSERT INTO ssh_host_keys (ip, port, key_type, fingerprint) '
            'VALUES (?, ?, ?, ?)',
            [endpoint.ip, endpoint.port, hostKey.type, hostKey.fingerprint],
          );
        }
        _database.execute('COMMIT');
      } on Object {
        _database.execute('ROLLBACK');
        rethrow;
      }
    } on ServerNotFoundException {
      rethrow;
    } on ServerRecordChangedException {
      rethrow;
    } on ServerHostKeyMismatchException {
      rethrow;
    } on Object {
      throw const ServerStorageException();
    }
  }

  @override
  Future<void> replaceHostKey({
    required int serverId,
    required DateTime expectedUpdatedAt,
    required ServerHostKey expectedHostKey,
    required ServerHostKey hostKey,
  }) async {
    _ensureOpen();
    try {
      _database.execute('BEGIN IMMEDIATE');
      try {
        final rows = _database.select(
          'SELECT ip, port, updated_at FROM servers WHERE id = ?',
          [serverId],
        );
        if (rows.isEmpty) throw const ServerNotFoundException();
        final row = rows.single;
        final endpoint = ServerEndpoint(
          ip: row['ip']! as String,
          port: row['port']! as int,
        );
        if (!endpoint.matches(hostKey.endpoint) ||
            !endpoint.matches(expectedHostKey.endpoint) ||
            row['updated_at'] !=
                expectedUpdatedAt.toUtc().millisecondsSinceEpoch) {
          throw const ServerRecordChangedException();
        }
        _database.execute(
          'UPDATE ssh_host_keys SET key_type = ?, fingerprint = ? '
          'WHERE ip = ? AND port = ? AND key_type = ? AND fingerprint = ?',
          [
            hostKey.type,
            hostKey.fingerprint,
            endpoint.ip,
            endpoint.port,
            expectedHostKey.type,
            expectedHostKey.fingerprint,
          ],
        );
        if (_database.select('SELECT changes() AS count').single['count'] !=
            1) {
          throw const ServerHostKeyMismatchException();
        }
        _database.execute('COMMIT');
      } on Object {
        _database.execute('ROLLBACK');
        rethrow;
      }
    } on ServerNotFoundException {
      rethrow;
    } on ServerRecordChangedException {
      rethrow;
    } on ServerHostKeyMismatchException {
      rethrow;
    } on Object {
      throw const ServerStorageException();
    }
  }

  @override
  Future<Server> updateServer(int id, ServerDraft draft) async {
    _ensureOpen();
    final errors = draft.validate();
    if (errors.isNotEmpty) throw ServerValidationException(errors);
    final moment = _clock().toUtc().millisecondsSinceEpoch;
    final password = draft.authMethod == ServerAuthMethod.password
        ? draft.password
        : null;
    final sshPrivateKey = draft.authMethod == ServerAuthMethod.ssh
        ? draft.sshPrivateKey
        : null;
    try {
      _database.execute('BEGIN IMMEDIATE');
      try {
        _database.execute(
          'UPDATE servers SET name = ?, ip = ?, port = ?, user = ?, '
          'auth_method = ?, password = ?, ssh_private_key = ?, '
          'updated_at = MAX(?, updated_at + 1) '
          'WHERE id = ?',
          [
            draft.name.trim(),
            draft.ip.trim(),
            int.parse(draft.port.trim()),
            draft.user.trim(),
            draft.authMethod.value,
            password,
            sshPrivateKey,
            moment,
            id,
          ],
        );
        if (_database.select('SELECT changes() AS count').single['count'] ==
            0) {
          throw const ServerNotFoundException();
        }
        final row = _database.select(
          'SELECT id, name, ip, port, user, auth_method, '
          'created_at, updated_at '
          'FROM servers WHERE id = ?',
          [id],
        ).single;
        final server = _serverFromRow(row);
        _database
          ..execute(
            "UPDATE managed_connections SET status = 'unknown' "
            'WHERE server_id = ?',
            [id],
          )
          ..execute('COMMIT');
        return server;
      } on Object {
        _database.execute('ROLLBACK');
        rethrow;
      }
    } on ServerNotFoundException {
      rethrow;
    } on Object {
      throw const ServerStorageException();
    }
  }

  @override
  Future<void> deleteServer(int id) async {
    _ensureOpen();
    try {
      _database.execute('DELETE FROM servers WHERE id = ?', [id]);
      if (_database.select('SELECT changes() AS count').single['count'] == 0) {
        throw const ServerNotFoundException();
      }
    } on ServerNotFoundException {
      rethrow;
    } on Object {
      throw const ServerStorageException();
    }
  }

  static Server _serverFromRow(Row row) => Server(
    id: row['id']! as int,
    name: row['name']! as String,
    ip: row['ip']! as String,
    port: row['port']! as int,
    user: row['user']! as String,
    authMethod: ServerAuthMethod.fromValue(row['auth_method']! as String),
    createdAt: DateTime.fromMillisecondsSinceEpoch(
      row['created_at']! as int,
      isUtc: true,
    ),
    updatedAt: DateTime.fromMillisecondsSinceEpoch(
      row['updated_at']! as int,
      isUtc: true,
    ),
  );

  void _ensureOpen() {
    if (_closed) {
      throw const ServerStorageException();
    }
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    await _session.release();
  }
}
