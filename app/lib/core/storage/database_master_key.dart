import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:freely/core/storage/encrypted_database_session.dart';

abstract class ServerMasterKeyStore {
  Future<String?> read();

  Future<void> write(String key);
}

class OsServerMasterKeyStore implements ServerMasterKeyStore {
  const new({
    FlutterSecureStorage? storage,
    this.keyName = 'freely_server_database_master_key',
  }) : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;
  final String keyName;

  @override
  Future<String?> read() => _storage.read(key: keyName);

  @override
  Future<void> write(String key) => _storage.write(key: keyName, value: key);
}

class ServerMasterKeyManager {
  const new(this._store);

  final ServerMasterKeyStore _store;

  Future<String> obtain({required bool databaseExists}) async {
    final stored = await _store.read();
    if (stored != null) {
      if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(stored)) {
        throw const EncryptedStorageException();
      }
      return stored;
    }
    if (databaseExists) {
      throw const EncryptedStorageException();
    }
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    final key = bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    await _store.write(key);
    return key;
  }
}
