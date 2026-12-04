import 'dart:async';
import 'dart:io';

import 'package:freely/core/storage/database_master_key.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

class EncryptedDatabaseSession {
  new _(this.database);

  static Future<void> _previousOpen = Future<void>.value();

  final Database database;
  int _owners = 1;
  bool _closed = false;

  void retain() {
    ensureOpen();
    _owners++;
  }

  void ensureOpen() {
    if (_closed) throw const EncryptedStorageException();
  }

  Future<void> release() async {
    if (_closed) return;
    _owners--;
    if (_owners == 0) {
      _closed = true;
      database.close();
    }
  }

  static Future<EncryptedDatabaseSession> open({
    ServerMasterKeyStore? keyStore,
    Directory? directory,
  }) async {
    final previous = _previousOpen;
    final release = Completer<void>();
    _previousOpen = release.future;
    try {
      await previous;
      return await _openLocked(keyStore: keyStore, directory: directory);
    } finally {
      release.complete();
    }
  }

  static Future<EncryptedDatabaseSession> _openLocked({
    required ServerMasterKeyStore? keyStore,
    required Directory? directory,
  }) async {
    Database? database;
    RandomAccessFile? lockFile;
    var isLocked = false;
    try {
      _verifyCipher();
      final supportDirectory =
          directory ?? await getApplicationSupportDirectory();
      await supportDirectory.create(recursive: true);
      lockFile = await File(
        '${supportDirectory.path}${Platform.pathSeparator}servers.db.lock',
      ).open(mode: FileMode.append);
      await lockFile.lock(FileLock.blockingExclusive, 0, 1);
      isLocked = true;
      final file = File(
        '${supportDirectory.path}${Platform.pathSeparator}servers.db',
      );
      final exists = file.existsSync();
      if (exists && _isPlaintextSqlite(file)) {
        throw const EncryptedStorageException();
      }
      final key = await ServerMasterKeyManager(
        keyStore ?? const OsServerMasterKeyStore(),
      ).obtain(databaseExists: exists);
      database = sqlite3.open(file.path);
      _applyKeyAndVerify(database, key);
      _verifySchema(database);
      return EncryptedDatabaseSession._(database);
    } on Object {
      _closeOnError(database);
      throw const EncryptedStorageException();
    } finally {
      if (lockFile != null) {
        try {
          try {
            if (isLocked) {
              await lockFile.unlock(0, 1);
            }
          } finally {
            await lockFile.close();
          }
        } on Object {
          _closeOnError(database);
          throw const EncryptedStorageException();
        }
      }
    }
  }

  static void _closeOnError(Database? database) {
    try {
      database?.close();
    } on Object {
      return;
    }
  }

  static void _verifyCipher() {
    final probe = sqlite3.openInMemory();
    try {
      final version = probe.select('PRAGMA cipher_version');
      if (version.isEmpty ||
          version.first.values.first is! String ||
          (version.first.values.first! as String).isEmpty) {
        throw const EncryptedStorageException();
      }
    } finally {
      probe.close();
    }
  }

  static void _applyKeyAndVerify(Database database, String key) {
    database
      ..execute('PRAGMA key = "x\'$key\'"')
      ..select('SELECT count(*) FROM sqlite_master');
  }

  static bool _isPlaintextSqlite(File file) {
    final reader = file.openSync();
    try {
      return String.fromCharCodes(reader.readSync(16)) ==
          'SQLite format 3\u0000';
    } finally {
      reader.closeSync();
    }
  }

  static void _verifySchema(Database database) {
    final version = database.select('PRAGMA user_version').single.values.single;
    if (version == 0) {
      final existingTables = database.select(
        'SELECT name FROM sqlite_master '
        "WHERE type = 'table' AND name = 'servers'",
      );
      if (existingTables.isNotEmpty) {
        throw const EncryptedStorageException();
      }
      database.execute('BEGIN IMMEDIATE');
      try {
        database
          ..execute(_serverTable)
          ..execute(_hostKeyTable)
          ..execute(_connectionTable)
          ..execute(_operationTable)
          ..execute(
            'ALTER TABLE managed_connections ADD COLUMN visible INTEGER '
            'NOT NULL DEFAULT 0 CHECK (visible IN (0, 1))',
          )
          ..execute(_profileTable)
          ..execute('PRAGMA user_version = 5')
          ..execute('COMMIT');
      } on Object {
        database.execute('ROLLBACK');
        rethrow;
      }
      database.execute('PRAGMA foreign_keys = ON');
      return;
    }
    if (version != 1 &&
        version != 2 &&
        version != 3 &&
        version != 4 &&
        version != 5) {
      throw const EncryptedStorageException();
    }
    _verifyServerTable(database);
    if (version == 1) {
      database.execute('BEGIN IMMEDIATE');
      try {
        database
          ..execute(_hostKeyTable)
          ..execute('PRAGMA user_version = 2')
          ..execute('COMMIT');
      } on Object {
        database.execute('ROLLBACK');
        rethrow;
      }
    }
    database.select(
      'SELECT ip, port, key_type, fingerprint FROM ssh_host_keys LIMIT 0',
    );
    if ((version! as int) < 3) {
      database.execute('BEGIN IMMEDIATE');
      try {
        database
          ..execute(_connectionTable)
          ..execute('PRAGMA user_version = 3')
          ..execute('COMMIT');
      } on Object {
        database.execute('ROLLBACK');
        rethrow;
      }
    }
    final connectionSchema = database.select(
      "SELECT sql FROM sqlite_master WHERE type = 'table' "
      "AND name = 'managed_connections'",
    );
    if (connectionSchema.length != 1 ||
        _schemaSignature(connectionSchema.single['sql']! as String) !=
            _schemaSignature(
              (version as int) < 4 ? _connectionTable : _connectionTableV4,
            )) {
      throw const EncryptedStorageException();
    }
    if (version < 4) {
      database.execute('BEGIN IMMEDIATE');
      try {
        database
          ..execute(
            'ALTER TABLE managed_connections ADD COLUMN visible INTEGER '
            'NOT NULL DEFAULT 0 CHECK (visible IN (0, 1))',
          )
          ..execute(
            'UPDATE managed_connections SET visible = 1 '
            "WHERE status IN ('configured', 'inactive', 'coreAbsent', "
            "'unknown')",
          )
          ..execute(_operationTable)
          ..execute('PRAGMA user_version = 4')
          ..execute('COMMIT');
      } on Object {
        database.execute('ROLLBACK');
        rethrow;
      }
    }
    database.select('SELECT visible FROM managed_connections LIMIT 0');
    final operationSchema = database.select(
      "SELECT sql FROM sqlite_master WHERE type = 'table' "
      "AND name = 'managed_connection_operations'",
    );
    if (operationSchema.length != 1 ||
        _schemaSignature(operationSchema.single['sql']! as String) !=
            _schemaSignature(_operationTable)) {
      throw const EncryptedStorageException();
    }
    if (version < 5) {
      database.execute('BEGIN IMMEDIATE');
      try {
        database.execute(_profileTable);
        _verifyProfileTable(database);
        database
          ..execute('PRAGMA user_version = 5')
          ..execute('COMMIT');
      } on Object {
        database.execute('ROLLBACK');
        rethrow;
      }
    } else {
      _verifyProfileTable(database);
    }
    database.execute('PRAGMA foreign_keys = ON');
  }

  static void _verifyProfileTable(Database database) {
    final schema = database.select(
      "SELECT sql FROM sqlite_master WHERE type = 'table' "
      "AND name = 'connection_profiles'",
    );
    if (schema.length != 1 ||
        schema.single['sql'] is! String ||
        _schemaSignature(schema.single['sql']! as String) !=
            _schemaSignature(_profileTable)) {
      throw const EncryptedStorageException();
    }
  }

  static void _verifyServerTable(Database database) {
    final columns = database.select('PRAGMA table_info(servers)');
    const expectedColumns = [
      ('id', 'INTEGER', 0, 1),
      ('name', 'TEXT', 1, 0),
      ('ip', 'TEXT', 1, 0),
      ('port', 'INTEGER', 1, 0),
      ('user', 'TEXT', 1, 0),
      ('auth_method', 'TEXT', 1, 0),
      ('password', 'TEXT', 0, 0),
      ('ssh_private_key', 'TEXT', 0, 0),
      ('created_at', 'INTEGER', 1, 0),
      ('updated_at', 'INTEGER', 1, 0),
    ];
    if (columns.length != expectedColumns.length) {
      throw const EncryptedStorageException();
    }
    for (var index = 0; index < columns.length; index++) {
      final column = columns[index];
      final expected = expectedColumns[index];
      if (column['cid'] != index ||
          column['name'] != expected.$1 ||
          column['type'] != expected.$2 ||
          column['notnull'] != expected.$3 ||
          column['pk'] != expected.$4 ||
          column['dflt_value'] != null) {
        throw const EncryptedStorageException();
      }
    }
    final rows = database.select(
      "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'servers'",
    );
    if (rows.length != 1 ||
        rows.single['sql'] is! String ||
        _schemaSignature(rows.single['sql']! as String) !=
            _schemaSignature(_serverTable)) {
      throw const EncryptedStorageException();
    }
  }

  static String _schemaSignature(String sql) =>
      RegExp(
            r"""'(?:''|[^'])*'|"(?:""|[^"])*"|[A-Za-z_][A-Za-z_0-9]*|[0-9]+|[^\s]""",
          )
          .allMatches(sql)
          .map((match) => match.group(0)!)
          .map((token) => token.startsWith("'") ? token : token.toLowerCase())
          .join(' ');

  static const _serverTable = '''
    CREATE TABLE servers (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL,
      ip TEXT NOT NULL,
      port INTEGER NOT NULL CHECK (port BETWEEN 1 AND 65535),
      user TEXT NOT NULL,
      auth_method TEXT NOT NULL CHECK (auth_method IN ('password', 'ssh')),
      password TEXT,
      ssh_private_key TEXT,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      CHECK (
        (auth_method = 'password' AND password IS NOT NULL AND ssh_private_key IS NULL)
        OR
        (auth_method = 'ssh' AND ssh_private_key IS NOT NULL AND password IS NULL)
      )
    )
  ''';

  static const _hostKeyTable = '''
    CREATE TABLE ssh_host_keys (
      ip TEXT NOT NULL,
      port INTEGER NOT NULL CHECK (port BETWEEN 1 AND 65535),
      key_type TEXT NOT NULL,
      fingerprint TEXT NOT NULL,
      PRIMARY KEY (ip, port)
    )
  ''';

  static const _connectionTable = '''
    CREATE TABLE managed_connections (
      id TEXT PRIMARY KEY,
      server_id INTEGER NOT NULL REFERENCES servers(id) ON DELETE CASCADE,
      name TEXT NOT NULL,
      type_id TEXT NOT NULL,
      port INTEGER NOT NULL CHECK (port BETWEEN 1 AND 65535),
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      status TEXT NOT NULL,
      payload_version INTEGER NOT NULL,
      payload TEXT NOT NULL,
      server_revision INTEGER NOT NULL,
      server_identity TEXT NOT NULL
    )
  ''';
  static String get _connectionTableV4 => _connectionTable.replaceFirst(
    'server_identity TEXT NOT NULL',
    'server_identity TEXT NOT NULL, visible INTEGER NOT NULL '
        'DEFAULT 0 CHECK (visible IN (0, 1))',
  );
  static const _profileTable = '''
    CREATE TABLE connection_profiles (
      id TEXT PRIMARY KEY,
      type_id TEXT NOT NULL,
      address TEXT NOT NULL,
      port INTEGER NOT NULL CHECK (port BETWEEN 1 AND 65535),
      name TEXT NOT NULL,
      revision INTEGER NOT NULL,
      payload_version INTEGER NOT NULL,
      payload TEXT NOT NULL
    )
  ''';
  static const _operationTable = '''
    CREATE TABLE managed_connection_operations (
      connection_id TEXT PRIMARY KEY REFERENCES managed_connections(id) ON DELETE CASCADE,
      operation_id TEXT NOT NULL UNIQUE,
      kind TEXT NOT NULL CHECK (kind IN ('update', 'delete')),
      original_updated_at INTEGER NOT NULL,
      local_only INTEGER NOT NULL CHECK (local_only IN (0, 1)),
      server_revision INTEGER NOT NULL,
      server_identity TEXT NOT NULL,
      candidate_name TEXT,
      candidate_port INTEGER,
      candidate_payload_version INTEGER,
      candidate_payload TEXT,
      candidate_updated_at INTEGER
    )
  ''';
}

class EncryptedStorageException implements Exception {
  const new();
  @override
  String toString() => 'EncryptedStorageException';
}
