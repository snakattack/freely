import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';

typedef ServerRepositoryFactory = Future<ServerRepository> Function();

abstract class ServerRepository {
  Future<List<Server>> listServers();

  Future<Server> addServer(ServerDraft draft);

  Future<ServerDraft> readServerDraft(int id, {DateTime? expectedUpdatedAt});

  Future<ServerHostKey?> readHostKey(ServerEndpoint endpoint);

  Future<void> trustHostKey({
    required int serverId,
    required DateTime expectedUpdatedAt,
    required ServerHostKey hostKey,
  });

  Future<void> replaceHostKey({
    required int serverId,
    required DateTime expectedUpdatedAt,
    required ServerHostKey expectedHostKey,
    required ServerHostKey hostKey,
  });

  Future<Server> updateServer(int id, ServerDraft draft);

  Future<void> deleteServer(int id);

  Future<void> close();
}

class ServerValidationException implements Exception {
  const new(this.errors);

  final Map<ServerField, ServerValidationCode> errors;
}

class ServerStorageException implements Exception {
  const new();

  @override
  String toString() => 'ServerStorageException';
}

class ServerNotFoundException implements Exception {
  const new();

  @override
  String toString() => 'ServerNotFoundException';
}

class ServerRecordChangedException implements Exception {
  const new();

  @override
  String toString() => 'ServerRecordChangedException';
}

class ServerHostKeyMismatchException implements Exception {
  const new();

  @override
  String toString() => 'ServerHostKeyMismatchException';
}
