import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/features/servers/application/server_providers.dart';
import 'package:freely/features/servers/application/server_state.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/domain/server_repository.dart';

final serversControllerProvider =
    AsyncNotifierProvider<ServersController, ServersState>(
      ServersController.new,
      isAutoDispose: true,
      retry: (retryCount, error) => null,
    );

class ServersController extends AsyncNotifier<ServersState> {
  late _ServerRepositorySession _session;

  @override
  Future<ServersState> build() async {
    final session = _ServerRepositorySession(
      ref.watch(serverRepositoryFactoryProvider),
    );
    _session = session;
    ref.onDispose(session.dispose);
    try {
      return ServersState(servers: await session.load());
    } on Object {
      Error.throwWithStackTrace(
        const ServerStorageException(),
        StackTrace.empty,
      );
    }
  }

  bool _isCurrent(_ServerRepositorySession session) =>
      ref.mounted && identical(session, _session);

  void _verifyConnectionRecord(Server expected) {
    if (!ref.mounted) throw const ServerRecordChangedException();
    final current = state.asData?.value;
    if (current == null) throw const ServerStorageException();
    final server = current.servers
        .where((server) => server.id == expected.id)
        .firstOrNull;
    if (server == null) throw const ServerNotFoundException();
    if (current.saving ||
        current.deleting ||
        server.updatedAt != expected.updatedAt) {
      throw const ServerRecordChangedException();
    }
  }

  Future<ServerDraft> readConnectionDraft(Server expected) async {
    _verifyConnectionRecord(expected);
    final session = _session;
    final draft = await session.readConnectionDraft(expected);
    if (!_isCurrent(session)) throw const ServerRecordChangedException();
    _verifyConnectionRecord(expected);
    return draft;
  }

  Future<ServerHostKey?> readHostKey(Server expected) async {
    _verifyConnectionRecord(expected);
    final session = _session;
    final key = await session.readHostKey(
      ServerEndpoint(ip: expected.ip, port: expected.port),
    );
    if (!_isCurrent(session)) throw const ServerRecordChangedException();
    _verifyConnectionRecord(expected);
    return key;
  }

  Future<void> trustHostKey(Server expected, ServerHostKey hostKey) async {
    _verifyConnectionRecord(expected);
    final session = _session;
    await session.trustHostKey(expected, hostKey);
    if (!_isCurrent(session)) throw const ServerRecordChangedException();
    _verifyConnectionRecord(expected);
  }

  Future<void> replaceHostKey(
    Server expected,
    ServerHostKey expectedHostKey,
    ServerHostKey hostKey,
  ) async {
    _verifyConnectionRecord(expected);
    final session = _session;
    await session.replaceHostKey(expected, expectedHostKey, hostKey);
    if (!_isCurrent(session)) throw const ServerRecordChangedException();
    _verifyConnectionRecord(expected);
  }

  Future<void> retry() async {
    if (!ref.mounted || state.isLoading || state.asData?.value.busy == true) {
      return;
    }
    final session = _session;
    state = const AsyncLoading();
    try {
      final servers = await session.load();
      if (_isCurrent(session)) {
        state = AsyncData(ServersState(servers: servers));
      }
    } on Object {
      if (_isCurrent(session)) {
        state = const AsyncError(ServerStorageException(), StackTrace.empty);
      }
    }
  }

  Future<ServerSaveResult> addServer(ServerDraft draft) async {
    if (!ref.mounted) return const ServerSaveIgnored();
    final snapshot = state.asData?.value;
    if (snapshot == null || snapshot.busy) return const ServerSaveIgnored();
    final errors = draft.validate();
    if (errors.isNotEmpty) return ServerSaveValidationFailure(errors);
    final session = _session;
    state = AsyncData(ServersState(servers: snapshot.servers, saving: true));
    try {
      final server = await session.addServer(draft);
      if (_isCurrent(session)) {
        state = AsyncData(ServersState(servers: [server, ...snapshot.servers]));
      }
      return ServerSaveSuccess(server);
    } on ServerValidationException catch (error) {
      return ServerSaveValidationFailure(error.errors);
    } on Object {
      return const ServerSaveStorageFailure();
    } finally {
      if (_isCurrent(session) && state.asData?.value.saving == true) {
        state = AsyncData(ServersState(servers: snapshot.servers));
      }
    }
  }

  Future<ServerEditResult> readServerDraft(int id) async {
    if (!ref.mounted) return const ServerEditIgnored();
    final snapshot = state.asData?.value;
    if (snapshot == null || snapshot.busy) return const ServerEditIgnored();
    if (!snapshot.servers.any((server) => server.id == id)) {
      return const ServerEditNotFound();
    }
    final session = _session;
    state = AsyncData(
      ServersState(servers: snapshot.servers, loadingDraft: true),
    );
    try {
      final draft = await session.readServerDraft(id);
      if (!_isCurrent(session)) return const ServerEditIgnored();
      return ServerEditSuccess(draft);
    } on ServerNotFoundException {
      return _isCurrent(session)
          ? const ServerEditNotFound()
          : const ServerEditIgnored();
    } on Object {
      return _isCurrent(session)
          ? const ServerEditStorageFailure()
          : const ServerEditIgnored();
    } finally {
      if (_isCurrent(session) && state.asData?.value.loadingDraft == true) {
        state = AsyncData(ServersState(servers: snapshot.servers));
      }
    }
  }

  Future<ServerSaveResult> updateServer(int id, ServerDraft draft) async {
    if (!ref.mounted) return const ServerSaveIgnored();
    final snapshot = state.asData?.value;
    if (snapshot == null || snapshot.busy) return const ServerSaveIgnored();
    if (!snapshot.servers.any((server) => server.id == id)) {
      return const ServerSaveNotFound();
    }
    final errors = draft.validate();
    if (errors.isNotEmpty) return ServerSaveValidationFailure(errors);
    final session = _session;
    state = AsyncData(ServersState(servers: snapshot.servers, saving: true));
    try {
      final server = await session.updateServer(id, draft);
      if (!_isCurrent(session)) return const ServerSaveIgnored();
      state = AsyncData(
        ServersState(
          servers: [
            for (final saved in snapshot.servers)
              if (saved.id == id) server else saved,
          ],
        ),
      );
      return ServerSaveSuccess(server);
    } on ServerValidationException catch (error) {
      return _isCurrent(session)
          ? ServerSaveValidationFailure(error.errors)
          : const ServerSaveIgnored();
    } on ServerNotFoundException {
      return _isCurrent(session)
          ? const ServerSaveNotFound()
          : const ServerSaveIgnored();
    } on Object {
      return _isCurrent(session)
          ? const ServerSaveStorageFailure()
          : const ServerSaveIgnored();
    } finally {
      if (_isCurrent(session) && state.asData?.value.saving == true) {
        state = AsyncData(ServersState(servers: snapshot.servers));
      }
    }
  }

  Future<ServerDeleteResult> deleteServer(int id) async {
    if (!ref.mounted) return const ServerDeleteIgnored();
    final snapshot = state.asData?.value;
    if (snapshot == null || snapshot.busy) return const ServerDeleteIgnored();
    if (!snapshot.servers.any((server) => server.id == id)) {
      return const ServerDeleteNotFound();
    }
    final session = _session;
    state = AsyncData(ServersState(servers: snapshot.servers, deleting: true));
    try {
      await session.deleteServer(id);
      if (!_isCurrent(session)) return const ServerDeleteIgnored();
      state = AsyncData(
        ServersState(
          servers: snapshot.servers.where((server) => server.id != id).toList(),
        ),
      );
      return const ServerDeleteSuccess();
    } on ServerNotFoundException {
      return _isCurrent(session)
          ? const ServerDeleteNotFound()
          : const ServerDeleteIgnored();
    } on Object {
      return _isCurrent(session)
          ? const ServerDeleteStorageFailure()
          : const ServerDeleteIgnored();
    } finally {
      if (_isCurrent(session) && state.asData?.value.deleting == true) {
        state = AsyncData(ServersState(servers: snapshot.servers));
      }
    }
  }
}

class _ServerRepositorySession {
  new(this._factory);

  final ServerRepositoryFactory _factory;
  ServerRepository? _repository;
  bool _disposed = false;
  bool _closed = false;
  int _pendingOperations = 0;

  Future<List<Server>> load() async {
    if (_disposed) throw const ServerStorageException();
    final repository = _repository ?? await _factory();
    _repository = repository;
    if (_disposed) {
      await _close();
      throw const ServerStorageException();
    }
    return await repository.listServers();
  }

  Future<Server> addServer(ServerDraft draft) =>
      _perform((repository) => repository.addServer(draft));

  Future<ServerDraft> readServerDraft(int id) =>
      _perform((repository) => repository.readServerDraft(id));

  Future<ServerDraft> readConnectionDraft(Server expected) => _perform(
    (repository) => repository.readServerDraft(
      expected.id,
      expectedUpdatedAt: expected.updatedAt,
    ),
  );

  Future<ServerHostKey?> readHostKey(ServerEndpoint endpoint) =>
      _perform((repository) => repository.readHostKey(endpoint));

  Future<void> trustHostKey(Server expected, ServerHostKey hostKey) => _perform(
    (repository) => repository.trustHostKey(
      serverId: expected.id,
      expectedUpdatedAt: expected.updatedAt,
      hostKey: hostKey,
    ),
  );

  Future<void> replaceHostKey(
    Server expected,
    ServerHostKey expectedHostKey,
    ServerHostKey hostKey,
  ) => _perform(
    (repository) => repository.replaceHostKey(
      serverId: expected.id,
      expectedUpdatedAt: expected.updatedAt,
      expectedHostKey: expectedHostKey,
      hostKey: hostKey,
    ),
  );

  Future<Server> updateServer(int id, ServerDraft draft) =>
      _perform((repository) => repository.updateServer(id, draft));

  Future<void> deleteServer(int id) =>
      _perform((repository) => repository.deleteServer(id));

  Future<T> _perform<T>(Future<T> Function(ServerRepository) operation) async {
    final repository = _repository;
    if (_disposed || repository == null) throw const ServerStorageException();
    _pendingOperations++;
    try {
      return await operation(repository);
    } finally {
      _pendingOperations--;
      if (_disposed && _pendingOperations == 0) await _close();
    }
  }

  void dispose() {
    _disposed = true;
    if (_pendingOperations == 0) unawaited(_close());
  }

  Future<void> _close() async {
    final repository = _repository;
    if (_closed || repository == null) return;
    _closed = true;
    try {
      await repository.close();
    } on Object {
      return;
    }
  }
}
