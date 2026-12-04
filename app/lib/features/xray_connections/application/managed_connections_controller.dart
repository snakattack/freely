import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:freely/core/ssh/ssh_command_executor.dart';
import 'package:freely/core/storage/storage_providers.dart';
import 'package:freely/features/servers/application/server_connection_controller.dart';
import 'package:freely/features/servers/application/servers_controller.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/xray/application/xray_controller.dart';
import 'package:freely/features/xray/data/ssh_xray_runtime.dart';
import 'package:freely/features/xray/domain/xray_runtime.dart';
import 'package:freely/features/xray_connections/application/managed_connection_service.dart';
import 'package:freely/features/xray_connections/data/managed_connection_repository.dart';
import 'package:freely/features/xray_connections/domain/managed_connection.dart';
import 'package:freely/features/xray_connections/protocols/vless_reality/vless_reality_handler.dart';

final connectionHandlersProvider = Provider<List<ConnectionTypeHandler>>(
  (ref) => const [VlessRealityHandler()],
);
final connectionTypesProvider = Provider<List<ConnectionTypeDescriptor>>(
  (ref) => ref
      .watch(connectionHandlersProvider)
      .map((h) => h.descriptor)
      .toList(growable: false),
);
final FutureProvider<ManagedConnectionRepository>
managedConnectionRepositoryProvider =
    FutureProvider.autoDispose<ManagedConnectionRepository>(
      retry: (count, error) => null,
      (ref) async {
        var disposed = false;
        ManagedConnectionRepository? repository;
        ref.onDispose(() {
          disposed = true;
          if (repository != null) unawaited(repository.close());
        });
        final session = await ref.watch(
          encryptedDatabaseSessionProvider.future,
        );
        if (disposed) {
          throw const ManagedConnectionException(
            ManagedConnectionError.storage,
          );
        }
        return repository = EncryptedManagedConnectionRepository(session);
      },
    );
typedef XrayRuntimeFactory = XrayRuntime Function(SshCommandExecutor executor);
final xrayRuntimeFactoryProvider = Provider<XrayRuntimeFactory>(
  (ref) => SshXrayRuntime.new,
);

class ManagedConnectionsState {
  const new({
    this.records = const [],
    this.users = const {},
    this.busy = false,
    this.stage,
    this.error,
    this.connectionError,
    this.refreshError,
    this.operation,
  });
  final List<ManagedXrayConnection> records;
  final Map<String, List<ManagedConnectionUser>> users;
  final bool busy;
  final ConnectionCreationStage? stage;
  final ManagedConnectionError? error;
  final ServerConnectionError? connectionError;
  final ManagedConnectionError? refreshError;
  final ManagedConnectionOperationKind? operation;
}

final NotifierProviderFamily<
  ManagedConnectionsController,
  ManagedConnectionsState,
  ServerConnectionTarget
>
managedConnectionsControllerProvider = NotifierProvider.autoDispose
    .family<
      ManagedConnectionsController,
      ManagedConnectionsState,
      ServerConnectionTarget
    >(ManagedConnectionsController.new);

class ManagedConnectionsController extends Notifier<ManagedConnectionsState> {
  new(this.target);
  final ServerConnectionTarget target;
  int _generation = 0;
  Future<void>? _refreshPending;
  @override
  ManagedConnectionsState build() {
    ref.watch(managedConnectionRepositoryProvider.future).ignore();
    ref.onDispose(() => _generation++);
    ref.listen(serverConnectionControllerProvider(target), (previous, next) {
      if (!next.connected && previous?.connected == true) {
        _generation++;
        state = ManagedConnectionsState(
          records: state.records
              .map((c) => c.withStatus(ManagedConnectionStatus.unknown))
              .toList(growable: false),
        );
      }
    });
    ref.listen(xrayControllerProvider(target), (previous, next) {
      if (previous?.operation != null && next.operation == null) {
        unawaited(Future<void>.microtask(refresh));
      }
    });
    unawaited(Future<void>.microtask(refresh));
    return const ManagedConnectionsState();
  }

  bool _current(int generation) => ref.mounted && generation == _generation;
  ManagedConnectionService _service(
    ManagedConnectionRepository repository,
    SshCommandExecutor executor,
  ) => ManagedConnectionService(
    repository: repository,
    executor: executor,
    runtime: ref.read(xrayRuntimeFactoryProvider)(executor),
    handlers: ref.read(connectionHandlersProvider),
  );
  Future<void> refresh() {
    final pending = _refreshPending;
    if (pending != null) return pending;
    final operation = _refresh();
    _refreshPending = operation;
    return operation.whenComplete(() => _refreshPending = null);
  }

  Future<void> _refresh() async {
    if (!ref.mounted || state.busy) return;
    final lease = ref.keepAlive();
    final generation = ++_generation;
    state = ManagedConnectionsState(
      records: state.records,
      users: state.users,
      busy: true,
      error: state.error,
      connectionError: state.connectionError,
    );
    try {
      final repository = await ref.read(
        managedConnectionRepositoryProvider.future,
      );
      var records = await repository.list(target.serverId);
      if (!_current(generation)) return;
      final connection = ref.read(serverConnectionControllerProvider(target));
      if (connection.connected &&
          !connection.busy &&
          !ref.read(xrayControllerProvider(target)).busy &&
          records.isNotEmpty) {
        records = await ref
            .read(serverConnectionControllerProvider(target).notifier)
            .runRemoteOperation((executor, password) async {
              final service = _service(repository, executor);
              final server = ref
                  .read(serversControllerProvider)
                  .asData!
                  .value
                  .servers
                  .singleWhere((s) => s.id == target.serverId);
              final key = await ref
                  .read(serversControllerProvider.notifier)
                  .readHostKey(server);
              if (key == null) {
                throw const ManagedConnectionException(
                  ManagedConnectionError.conflict,
                );
              }
              final identity =
                  '${server.ip}:${server.port}:${key.type}:${key.fingerprint}';
              final next = <ManagedXrayConnection>[];
              for (final record in records) {
                next.add(
                  await service.inspectRecord(
                    record,
                    serverRevision: target.updatedAt,
                    serverIdentity: identity,
                    privileged: true,
                    sudoPassword: password,
                  ),
                );
              }
              return next;
            }, privileged: true);
      } else {
        records = records
            .map((c) => c.withStatus(ManagedConnectionStatus.unknown))
            .toList(growable: false);
      }
      final users = await _users(repository, records);
      if (_current(generation)) {
        state = ManagedConnectionsState(
          records: records.where((r) => r.visible).toList(growable: false),
          users: users,
          error: state.error,
          connectionError: state.connectionError,
        );
      }
    } on Object {
      if (_current(generation)) {
        state = ManagedConnectionsState(
          records: state.records,
          users: state.users,
          error: state.error,
          connectionError: state.connectionError,
          refreshError: ManagedConnectionError.storage,
        );
      }
    } finally {
      lease.close();
    }
  }

  Future<Map<String, List<ManagedConnectionUser>>> _users(
    ManagedConnectionRepository repository,
    List<ManagedXrayConnection> records,
  ) async {
    final result = <String, List<ManagedConnectionUser>>{};
    for (final record in records.where((r) => r.visible)) {
      final handler = ref
          .read(connectionHandlersProvider)
          .where((h) => h.descriptor.id == record.typeId)
          .firstOrNull;
      if (handler is! ConnectionUserHandler) {
        continue;
      }
      final intent = await repository.read(record.id);
      try {
        result[record.id] = (handler! as ConnectionUserHandler).users(
          handler.decode(
            intent.payloadVersion,
            intent.payload,
            tag: record.tag,
          ),
        );
      } on ManagedConnectionException catch (error) {
        if (error.code != ManagedConnectionError.unsupportedPayload &&
            error.code != ManagedConnectionError.unsupportedType) {
          rethrow;
        }
      }
    }
    return Map.unmodifiable(
      result.map(
        (id, users) =>
            MapEntry(id, List<ManagedConnectionUser>.unmodifiable(users)),
      ),
    );
  }

  Future<bool> addUser(
    String connectionId,
    String name, {
    String? sudoPassword,
  }) => _mutate(
    ManagedConnectionOperationKind.update,
    id: connectionId,
    userName: name,
    sudoPassword: sudoPassword,
  );
  Future<bool> deleteUser(
    String connectionId,
    String userId, {
    String? sudoPassword,
  }) => _mutate(
    ManagedConnectionOperationKind.update,
    id: connectionId,
    userId: userId,
    sudoPassword: sudoPassword,
  );

  Future<String?> exportUser(String connectionId, String userId) async {
    if (!ref.mounted || state.busy) {
      return null;
    }
    final connection = ref.read(serverConnectionControllerProvider(target));
    if (!connection.connected ||
        connection.busy ||
        ref.read(xrayControllerProvider(target)).busy) {
      return null;
    }
    final generation = ++_generation;
    final lease = ref.keepAlive();
    state = ManagedConnectionsState(
      records: state.records,
      users: state.users,
      busy: true,
    );
    try {
      final repository = await ref.read(
        managedConnectionRepositoryProvider.future,
      );
      if (!_current(generation)) {
        return null;
      }
      final server = ref
          .read(serversControllerProvider)
          .asData
          ?.value
          .servers
          .where((s) => s.id == target.serverId)
          .firstOrNull;
      if (server == null || server.updatedAt != target.updatedAt) {
        throw const ManagedConnectionException(ManagedConnectionError.conflict);
      }
      final key = await ref
          .read(serversControllerProvider.notifier)
          .readHostKey(server);
      if (key == null) {
        throw const ManagedConnectionException(ManagedConnectionError.conflict);
      }
      if (!_current(generation)) {
        return null;
      }
      final result = await ref
          .read(serverConnectionControllerProvider(target).notifier)
          .runRemoteOperation((executor, password) async {
            final original = await repository.read(connectionId);
            if (original.connection.serverId != target.serverId) {
              throw const ManagedConnectionException(
                ManagedConnectionError.conflict,
              );
            }
            return await _service(repository, executor).exportUser(
              id: connectionId,
              userId: userId,
              serverIdentity:
                  '${server.ip}:${server.port}:${key.type}:${key.fingerprint}',
              serverAddress: server.ip,
              sudoPassword: password,
            );
          }, privileged: true);
      if (!_current(generation)) {
        return null;
      }
      state = ManagedConnectionsState(
        records: state.records,
        users: state.users,
      );
      return result;
    } on ManagedConnectionException catch (error) {
      if (_current(generation)) {
        state = ManagedConnectionsState(
          records: state.records,
          users: state.users,
          error: error.code,
        );
      }
    } on ServerConnectionException catch (error) {
      if (_current(generation)) {
        state = ManagedConnectionsState(
          records: state.records,
          users: state.users,
          connectionError: error.code,
        );
      }
    } on Object {
      if (_current(generation)) {
        state = ManagedConnectionsState(
          records: state.records,
          users: state.users,
          error: ManagedConnectionError.runtimeUnavailable,
        );
      }
    } finally {
      lease.close();
    }
    return null;
  }

  Future<({String name, String typeId, ConnectionDraft draft})?> editDraft(
    String id,
  ) async {
    if (!ref.mounted || state.busy) return null;
    final generation = _generation;
    final lease = ref.keepAlive();
    try {
      final repository = await ref.read(
        managedConnectionRepositoryProvider.future,
      );
      final intent = await repository.read(id);
      if (!_current(generation) ||
          intent.connection.serverId != target.serverId ||
          !intent.connection.visible) {
        return null;
      }
      final handler = ref
          .read(connectionHandlersProvider)
          .where((h) => h.descriptor.id == intent.connection.typeId)
          .firstOrNull;
      if (handler == null) {
        throw const ManagedConnectionException(
          ManagedConnectionError.unsupportedType,
        );
      }
      return (
        name: intent.connection.name,
        typeId: intent.connection.typeId,
        draft: handler.editDraft(
          handler.decode(
            intent.payloadVersion,
            intent.payload,
            tag: intent.connection.tag,
          ),
        ),
      );
    } on ManagedConnectionException catch (error) {
      if (_current(generation)) {
        state = ManagedConnectionsState(
          records: state.records,
          users: state.users,
          error: error.code,
        );
      }
    } on Object {
      if (_current(generation)) {
        state = ManagedConnectionsState(
          records: state.records,
          users: state.users,
          error: ManagedConnectionError.storage,
        );
      }
    } finally {
      lease.close();
    }
    return null;
  }

  Future<bool> create(
    String name,
    String typeId,
    ConnectionDraft draft, {
    String? sudoPassword,
  }) => _mutate(
    ManagedConnectionOperationKind.create,
    name: name,
    typeId: typeId,
    draft: draft,
    sudoPassword: sudoPassword,
  );
  Future<bool> update(
    String id,
    String name,
    ConnectionDraft draft, {
    String? sudoPassword,
  }) => _mutate(
    ManagedConnectionOperationKind.update,
    id: id,
    name: name,
    draft: draft,
    sudoPassword: sudoPassword,
  );
  Future<bool> delete(String id, {String? sudoPassword}) => _mutate(
    ManagedConnectionOperationKind.delete,
    id: id,
    sudoPassword: sudoPassword,
  );

  Future<bool> _mutate(
    ManagedConnectionOperationKind kind, {
    String? id,
    String? name,
    String? typeId,
    ConnectionDraft? draft,
    String? userName,
    String? userId,
    String? sudoPassword,
  }) async {
    if (!ref.mounted || state.busy) return false;
    final connection = ref.read(serverConnectionControllerProvider(target));
    if (!connection.connected ||
        connection.busy ||
        ref.read(xrayControllerProvider(target)).busy) {
      return false;
    }
    final lease = ref.keepAlive();
    final generation = ++_generation;
    state = ManagedConnectionsState(
      records: state.records,
      users: state.users,
      busy: true,
      stage: ConnectionCreationStage.checking,
      operation: kind,
    );
    try {
      final repository = await ref.read(
        managedConnectionRepositoryProvider.future,
      );
      if (!_current(generation)) {
        lease.close();
        return false;
      }
      final server = ref
          .read(serversControllerProvider)
          .asData
          ?.value
          .servers
          .where((s) => s.id == target.serverId)
          .firstOrNull;
      if (server == null || server.updatedAt != target.updatedAt) {
        throw const ManagedConnectionException(ManagedConnectionError.conflict);
      }
      final key = await ref
          .read(serversControllerProvider.notifier)
          .readHostKey(server);
      if (key == null) {
        throw const ManagedConnectionException(ManagedConnectionError.conflict);
      }
      if (!_current(generation)) {
        lease.close();
        return false;
      }
      final result = await ref
          .read(serverConnectionControllerProvider(target).notifier)
          .runRemoteOperation(
            (executor, password) async {
              final service = _service(repository, executor);
              final identity =
                  '${server.ip}:${server.port}:${key.type}:${key.fingerprint}';
              void progress(ConnectionCreationStage stage) {
                if (_current(generation)) {
                  state = ManagedConnectionsState(
                    records: state.records,
                    users: state.users,
                    busy: true,
                    stage: stage,
                    operation: kind,
                  );
                }
              }

              if (id != null) {
                final original = await repository.read(id);
                if (original.connection.serverId != target.serverId) {
                  throw const ManagedConnectionException(
                    ManagedConnectionError.conflict,
                  );
                }
              }
              if (userName != null || userId != null) {
                return await service.changeUser(
                  id: id!,
                  name: userName,
                  userId: userId,
                  serverRevision: target.updatedAt,
                  serverIdentity: identity,
                  progress: progress,
                  sudoPassword: password,
                );
              }
              if (kind == ManagedConnectionOperationKind.update) {
                return await service.update(
                  id: id!,
                  serverRevision: target.updatedAt,
                  serverIdentity: identity,
                  serverAddress: server.ip,
                  name: name!,
                  draft: draft!,
                  sudoPassword: password,
                  progress: progress,
                );
              }
              if (kind == ManagedConnectionOperationKind.delete) {
                return await service.delete(
                  id: id!,
                  serverRevision: target.updatedAt,
                  serverIdentity: identity,
                  sudoPassword: password,
                  progress: progress,
                );
              }
              final created = await service.create(
                serverId: target.serverId,
                serverRevision: target.updatedAt,
                serverIdentity: identity,
                serverAddress: server.ip,
                name: name!,
                typeId: typeId!,
                draft: draft!,
                sudoPassword: password,
                progress: progress,
              );
              if (created.status == ManagedConnectionStatus.unknown) {
                throw const ManagedConnectionException(
                  ManagedConnectionError.unconfirmed,
                );
              }
              return created.status == ManagedConnectionStatus.configured;
            },
            privileged: true,
            sudoPassword: sudoPassword,
          );
      final records = await repository.list(target.serverId);
      final users = await _users(repository, records);
      if (_current(generation)) {
        state = ManagedConnectionsState(
          records: records.where((r) => r.visible).toList(growable: false),
          users: users,
          error: result ? null : ManagedConnectionError.commandFailed,
        );
      }
      lease.close();
      return _current(generation) && result;
    } on ManagedConnectionException catch (error) {
      if (_current(generation)) {
        state = ManagedConnectionsState(
          records: state.records,
          users: state.users,
          error: error.code,
        );
      }
    } on ServerConnectionException catch (error) {
      if (_current(generation)) {
        state = ManagedConnectionsState(
          records: state.records,
          users: state.users,
          connectionError: error.code,
        );
      }
    } on XrayRuntimeException catch (error) {
      if (_current(generation)) {
        state = ManagedConnectionsState(
          records: state.records,
          users: state.users,
          error: error.commandSubmitted
              ? ManagedConnectionError.unconfirmed
              : switch (error.code) {
                  XrayRuntimeError.permissionDenied =>
                    ManagedConnectionError.sudoRequired,
                  XrayRuntimeError.unsupportedLayout =>
                    ManagedConnectionError.unsupportedLayout,
                  _ => ManagedConnectionError.runtimeUnavailable,
                },
        );
      }
    } on Object {
      if (_current(generation)) {
        state = ManagedConnectionsState(
          records: state.records,
          users: state.users,
          error: ManagedConnectionError.unconfirmed,
        );
      }
    }
    if (_current(generation)) {
      try {
        final repository = await ref.read(
          managedConnectionRepositoryProvider.future,
        );
        final records = await repository.list(target.serverId);
        final users = await _users(repository, records);
        if (_current(generation)) {
          state = ManagedConnectionsState(
            records: records.where((r) => r.visible).toList(growable: false),
            users: users,
            error: state.error,
            connectionError: state.connectionError,
          );
        }
      } on Object {
        if (_current(generation)) {
          state = ManagedConnectionsState(
            records: state.records,
            users: state.users,
            error: state.error ?? ManagedConnectionError.storage,
            connectionError: state.connectionError,
          );
        }
      }
    }
    lease.close();
    return false;
  }
}
