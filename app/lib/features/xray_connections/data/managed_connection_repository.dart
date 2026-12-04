import 'package:freely/core/storage/encrypted_database_session.dart';
import 'package:freely/features/xray_connections/domain/managed_connection.dart';
import 'package:sqlite3/sqlite3.dart';

class EncryptedManagedConnectionRepository
    implements ManagedConnectionRepository {
  new(this._session) {
    _session.retain();
  }
  final EncryptedDatabaseSession _session;
  bool _closed = false;
  Database get _database {
    if (_closed) {
      throw const ManagedConnectionException(ManagedConnectionError.storage);
    }
    _session.ensureOpen();
    return _session.database;
  }

  ManagedXrayConnection _metadata(Row row) => ManagedXrayConnection(
    id: row['id']! as String,
    serverId: row['server_id']! as int,
    name: row['name']! as String,
    typeId: row['type_id']! as String,
    port: row['port']! as int,
    createdAt: DateTime.fromMillisecondsSinceEpoch(
      row['created_at']! as int,
      isUtc: true,
    ),
    updatedAt: DateTime.fromMillisecondsSinceEpoch(
      row['updated_at']! as int,
      isUtc: true,
    ),
    visible: row['visible'] == 1,
    status:
        ManagedConnectionStatus.values
            .where((v) => v.name == row['status'])
            .firstOrNull ??
        ManagedConnectionStatus.unknown,
  );
  @override
  Future<List<ManagedXrayConnection>> list(int serverId) async {
    try {
      return _database
          .select(
            'SELECT id, server_id, name, type_id, port, '
            'created_at, updated_at, status, visible '
            'FROM managed_connections WHERE server_id = ? '
            'ORDER BY created_at, id',
            [serverId],
          )
          .map(_metadata)
          .toList(growable: false);
    } on Object {
      throw const ManagedConnectionException(ManagedConnectionError.storage);
    }
  }

  @override
  Future<ConnectionIntent> read(String id) async => _read(id);

  ConnectionIntent _read(String id) {
    try {
      final row = _database.select(
        'SELECT * FROM managed_connections WHERE id = ?',
        [id],
      ).single;
      return ConnectionIntent(
        connection: _metadata(row),
        payloadVersion: row['payload_version']! as int,
        payload: row['payload']! as String,
        serverIdentity: row['server_identity']! as String,
        serverRevision: DateTime.fromMillisecondsSinceEpoch(
          row['server_revision']! as int,
          isUtc: true,
        ),
      );
    } on Object {
      throw const ManagedConnectionException(ManagedConnectionError.storage);
    }
  }

  @override
  Future<void> saveIntent(ConnectionIntent intent) async {
    final c = intent.connection;
    try {
      _database.execute('BEGIN IMMEDIATE');
      try {
        final parent = _database.select(
          'SELECT updated_at FROM servers WHERE id = ?',
          [c.serverId],
        );
        if (parent.length != 1 ||
            parent.single['updated_at'] !=
                intent.serverRevision.toUtc().millisecondsSinceEpoch) {
          throw const ManagedConnectionException(
            ManagedConnectionError.conflict,
          );
        }
        _database
          ..execute(
            'INSERT INTO managed_connections '
            '(id, server_id, name, type_id, port, created_at, updated_at, '
            'status, payload_version, payload, server_revision, '
            'server_identity, visible) '
            'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [
              c.id,
              c.serverId,
              c.name,
              c.typeId,
              c.port,
              c.createdAt.millisecondsSinceEpoch,
              c.updatedAt.millisecondsSinceEpoch,
              c.status.name,
              intent.payloadVersion,
              intent.payload,
              intent.serverRevision.toUtc().millisecondsSinceEpoch,
              intent.serverIdentity,
              if (c.visible) 1 else 0,
            ],
          )
          ..execute('COMMIT');
      } on Object {
        _database.execute('ROLLBACK');
        rethrow;
      }
    } on ManagedConnectionException {
      rethrow;
    } on Object {
      throw const ManagedConnectionException(ManagedConnectionError.storage);
    }
  }

  @override
  Future<void> setStatus(String id, ManagedConnectionStatus status) async {
    try {
      _database.execute(
        'UPDATE managed_connections SET status = ? WHERE id = ?',
        [status.name, id],
      );
      if (_database.updatedRows != 1) {
        throw const ManagedConnectionException(ManagedConnectionError.storage);
      }
    } on Object {
      throw const ManagedConnectionException(ManagedConnectionError.storage);
    }
  }

  @override
  Future<void> setVisible(String id, {required bool visible}) async {
    try {
      _database.execute(
        'UPDATE managed_connections SET visible = ? WHERE id = ?',
        [if (visible) 1 else 0, id],
      );
      if (_database.updatedRows != 1) {
        throw const ManagedConnectionException(ManagedConnectionError.storage);
      }
    } on Object {
      throw const ManagedConnectionException(ManagedConnectionError.storage);
    }
  }

  @override
  Future<ConnectionPendingOperation?> pending(String id) async => _pending(id);

  ConnectionPendingOperation? _pending(String id) {
    try {
      final rows = _database.select(
        'SELECT * FROM managed_connection_operations WHERE connection_id = ?',
        [id],
      );
      if (rows.isEmpty) return null;
      final row = rows.single;
      final original = _read(id);
      if (original.connection.updatedAt.millisecondsSinceEpoch !=
          row['original_updated_at']) {
        throw const ManagedConnectionException(ManagedConnectionError.conflict);
      }
      final revision = DateTime.fromMillisecondsSinceEpoch(
        row['server_revision']! as int,
        isUtc: true,
      );
      final identity = row['server_identity']! as String;
      final kind = ManagedConnectionOperationKind.values.singleWhere(
        (v) => v.name == row['kind'],
      );
      return ConnectionPendingOperation(
        operationId: row['operation_id']! as String,
        localOnly: row['local_only'] == 1,
        kind: kind,
        original: original,
        serverRevision: revision,
        serverIdentity: identity,
        candidate: kind == ManagedConnectionOperationKind.delete
            ? null
            : ConnectionIntent(
                connection: ManagedXrayConnection(
                  id: id,
                  serverId: original.connection.serverId,
                  name: row['candidate_name']! as String,
                  typeId: original.connection.typeId,
                  port: row['candidate_port']! as int,
                  createdAt: original.connection.createdAt,
                  updatedAt: DateTime.fromMillisecondsSinceEpoch(
                    row['candidate_updated_at']! as int,
                    isUtc: true,
                  ),
                  visible: original.connection.visible,
                ),
                payloadVersion: row['candidate_payload_version']! as int,
                payload: row['candidate_payload']! as String,
                serverRevision: revision,
                serverIdentity: identity,
              ),
      );
    } on ManagedConnectionException {
      rethrow;
    } on Object {
      throw const ManagedConnectionException(ManagedConnectionError.storage);
    }
  }

  void _parent(int serverId, DateTime revision) {
    final parent = _database.select(
      'SELECT updated_at FROM servers WHERE id = ?',
      [serverId],
    );
    if (parent.length != 1 ||
        parent.single['updated_at'] !=
            revision.toUtc().millisecondsSinceEpoch) {
      throw const ManagedConnectionException(ManagedConnectionError.conflict);
    }
  }

  Future<void> _transaction(void Function() action) async {
    try {
      _database.execute('BEGIN IMMEDIATE');
      try {
        action();
        _database.execute('COMMIT');
      } on Object {
        _database.execute('ROLLBACK');
        rethrow;
      }
    } on ManagedConnectionException {
      rethrow;
    } on Object {
      throw const ManagedConnectionException(ManagedConnectionError.storage);
    }
  }

  @override
  Future<void> beginOperation(
    ConnectionPendingOperation operation,
  ) => _transaction(() {
    final original = operation.original;
    final c = original.connection;
    _parent(c.serverId, operation.serverRevision);
    final current = _read(c.id);
    final candidate = operation.candidate;
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(operation.operationId) ||
        operation.operationId == c.id ||
        candidate != null &&
            (candidate.connection.id != c.id ||
                candidate.connection.serverId != c.serverId ||
                candidate.connection.typeId != c.typeId ||
                candidate.connection.createdAt != c.createdAt ||
                candidate.serverIdentity != operation.serverIdentity ||
                candidate.serverRevision != operation.serverRevision) ||
        operation.kind == ManagedConnectionOperationKind.delete &&
            candidate != null ||
        current.connection.updatedAt.millisecondsSinceEpoch !=
            c.updatedAt.millisecondsSinceEpoch ||
        current.connection.name != c.name ||
        current.payload != original.payload ||
        current.payloadVersion != original.payloadVersion ||
        current.serverIdentity != operation.serverIdentity ||
        operation.kind == ManagedConnectionOperationKind.create ||
        (operation.kind == ManagedConnectionOperationKind.update &&
            operation.candidate == null)) {
      throw const ManagedConnectionException(ManagedConnectionError.conflict);
    }
    _database.execute(
      'INSERT INTO managed_connection_operations '
      '(connection_id, operation_id, kind, original_updated_at, local_only, '
      'server_revision, server_identity, candidate_name, candidate_port, '
      'candidate_payload_version, candidate_payload, candidate_updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        c.id,
        operation.operationId,
        operation.kind.name,
        c.updatedAt.millisecondsSinceEpoch,
        if (operation.localOnly) 1 else 0,
        operation.serverRevision.toUtc().millisecondsSinceEpoch,
        operation.serverIdentity,
        candidate?.connection.name,
        candidate?.connection.port,
        candidate?.payloadVersion,
        candidate?.payload,
        candidate?.connection.updatedAt.millisecondsSinceEpoch,
      ],
    );
  });

  ConnectionPendingOperation _operation(
    String operationId,
    DateTime revision,
    String identity,
  ) {
    final row = _database.select(
      'SELECT connection_id FROM managed_connection_operations '
      'WHERE operation_id = ?',
      [operationId],
    ).single;
    final operation = _pending(row['connection_id']! as String)!;
    _parent(operation.original.connection.serverId, revision);
    if (operation.serverIdentity != identity) {
      throw const ManagedConnectionException(ManagedConnectionError.conflict);
    }
    return operation;
  }

  @override
  Future<void> commitOperation(
    String operationId, {
    required DateTime serverRevision,
    required String serverIdentity,
  }) => _transaction(() {
    final operation = _operation(operationId, serverRevision, serverIdentity);
    final id = operation.original.connection.id;
    if (operation.kind == ManagedConnectionOperationKind.delete) {
      _database.execute('DELETE FROM managed_connections WHERE id = ?', [id]);
    } else {
      final candidate = operation.candidate!;
      final c = candidate.connection;
      _database.execute(
        'UPDATE managed_connections SET name = ?, port = ?, updated_at = ?, '
        'payload_version = ?, payload = ?, server_revision = ?, '
        'server_identity = ?, status = ?, visible = 1 WHERE id = ?',
        [
          c.name,
          c.port,
          c.updatedAt.millisecondsSinceEpoch,
          candidate.payloadVersion,
          candidate.payload,
          serverRevision.toUtc().millisecondsSinceEpoch,
          serverIdentity,
          ManagedConnectionStatus.configured.name,
          id,
        ],
      );
    }
    _database.execute(
      'DELETE FROM managed_connection_operations WHERE operation_id = ?',
      [operationId],
    );
  });

  @override
  Future<void> rejectOperation(
    String operationId, {
    required DateTime serverRevision,
    required String serverIdentity,
  }) => _transaction(() {
    _operation(operationId, serverRevision, serverIdentity);
    _database.execute(
      'DELETE FROM managed_connection_operations WHERE operation_id = ?',
      [operationId],
    );
  });

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _session.release();
  }
}
