import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/core/storage/encrypted_database_session.dart';
import 'package:freely/core/storage/storage_providers.dart';
import 'package:freely/features/connections/data/vless_reality_profile_importer.dart';
import 'package:freely/features/connections/domain/connection_profile.dart';
import 'package:sqlite3/sqlite3.dart';

final FutureProvider<ConnectionProfileRepository>
connectionProfileRepositoryProvider =
    FutureProvider.autoDispose<ConnectionProfileRepository>(
      retry: (count, error) => null,
      (ref) async {
        var disposed = false;
        ConnectionProfileRepository? repository;
        ref.onDispose(() {
          disposed = true;
          if (repository != null) unawaited(repository.close());
        });
        try {
          final session = await ref.watch(
            encryptedDatabaseSessionProvider.future,
          );
          if (disposed) {
            throw const ConnectionProfileException(
              ConnectionProfileError.storage,
            );
          }
          return repository = EncryptedConnectionProfileRepository(session);
        } on Object {
          throw const ConnectionProfileException(
            ConnectionProfileError.storage,
          );
        }
      },
    );

class EncryptedConnectionProfileRepository
    implements ConnectionProfileRepository {
  new(this._session) {
    _session.retain();
  }
  final EncryptedDatabaseSession _session;
  bool _closed = false;
  Database get _database {
    if (_closed) {
      throw const ConnectionProfileException(ConnectionProfileError.storage);
    }
    _session.ensureOpen();
    return _session.database;
  }

  ConnectionProfileSummary _summary(Row row) {
    final summary = ConnectionProfileSummary(
      id: row['id']! as String,
      typeId: row['type_id']! as String,
      address: row['address']! as String,
      port: row['port']! as int,
      name: row['name']! as String,
      revision: DateTime.fromMillisecondsSinceEpoch(
        row['revision']! as int,
        isUtc: true,
      ),
    );
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(summary.id) ||
        summary.typeId != 'vless-reality' ||
        VlessRealityProfileImporter.normalizeAddress(summary.address) !=
            summary.address ||
        summary.port < 1 ||
        summary.port > 65535 ||
        !VlessRealityProfileImporter.validName(summary.name)) {
      throw const ConnectionProfileException(ConnectionProfileError.storage);
    }
    return summary;
  }

  @override
  Future<List<ConnectionProfileSummary>> list() async {
    try {
      return _database
          .select(
            'SELECT id, type_id, address, port, name, revision '
            'FROM connection_profiles ORDER BY revision, id',
          )
          .map(_summary)
          .toList(growable: false);
    } on Object {
      throw const ConnectionProfileException(ConnectionProfileError.storage);
    }
  }

  @override
  Future<ConnectionProfile> read(String id) async {
    try {
      final rows = _database.select(
        'SELECT * FROM connection_profiles WHERE id = ?',
        [id],
      );
      if (rows.isEmpty) {
        throw const ConnectionProfileException(ConnectionProfileError.notFound);
      }
      final row = rows.single;
      final summary = _summary(row);
      if (row['payload_version'] != 1) {
        throw const ConnectionProfileException(ConnectionProfileError.storage);
      }
      final data =
          jsonDecode(row['payload']! as String) as Map<String, dynamic>;
      final parameters = VlessRealityParameters(
        uuid: data['uuid'] as String,
        flow: data['flow'] as String,
        encryption: data['encryption'] as String,
        transport: data['transport'] as String,
        serverName: data['serverName'] as String,
        publicKey: data['publicKey'] as String,
        shortId: data['shortId'] as String,
        fingerprint: data['fingerprint'] as String,
      );
      if (!VlessRealityProfileImporter.validParameters(parameters)) {
        throw const ConnectionProfileException(ConnectionProfileError.storage);
      }
      return ConnectionProfile(summary: summary, parameters: parameters);
    } on ConnectionProfileException {
      rethrow;
    } on Object {
      throw const ConnectionProfileException(ConnectionProfileError.storage);
    }
  }

  @override
  Future<ConnectionProfileSummary> importUri(String uri) async {
    final imported = const VlessRealityProfileImporter().parse(uri);
    final random = Random.secure();
    final summary = ConnectionProfileSummary(
      id: List<int>.generate(
        16,
        (_) => random.nextInt(256),
      ).map((v) => v.toRadixString(16).padLeft(2, '0')).join(),
      typeId: 'vless-reality',
      address: imported.address,
      port: imported.port,
      name: imported.name,
      revision: DateTime.fromMillisecondsSinceEpoch(
        DateTime.now().millisecondsSinceEpoch,
        isUtc: true,
      ),
    );
    final p = imported.parameters;
    final payload = jsonEncode({
      'uuid': p.uuid,
      'flow': p.flow,
      'encryption': p.encryption,
      'transport': p.transport,
      'serverName': p.serverName,
      'publicKey': p.publicKey,
      'shortId': p.shortId,
      'fingerprint': p.fingerprint,
    });
    try {
      final database = _database..execute('BEGIN IMMEDIATE');
      try {
        database
          ..execute(
            'INSERT INTO connection_profiles '
            '(id, type_id, address, port, name, revision, '
            'payload_version, payload) '
            'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
            [
              summary.id,
              summary.typeId,
              summary.address,
              summary.port,
              summary.name,
              summary.revision.millisecondsSinceEpoch,
              1,
              payload,
            ],
          )
          ..execute('COMMIT');
      } on Object {
        database.execute('ROLLBACK');
        rethrow;
      }
      return summary;
    } on Object {
      throw const ConnectionProfileException(ConnectionProfileError.storage);
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _session.release();
    } on Object {
      throw const ConnectionProfileException(ConnectionProfileError.storage);
    }
  }
}
