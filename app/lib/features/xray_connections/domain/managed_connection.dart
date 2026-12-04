import 'package:freely/core/ssh/ssh_command_executor.dart';

enum ManagedConnectionStatus {
  creating,
  configured,
  inactive,
  error,
  unknown,
  coreAbsent,
  unsupported,
}

enum ManagedConnectionOperationKind { create, update, delete }

enum ConnectionCreationStage {
  checking,
  preparing,
  saving,
  validating,
  applying,
  confirming,
}

enum ManagedConnectionError {
  sudoRequired,
  invalidName,
  invalidPort,
  invalidTarget,
  portBusy,
  targetUnavailable,
  targetToolUnavailable,
  invalidKeys,
  unsupportedType,
  unsupportedPayload,
  commandFailed,
  storage,
  conflict,
  unconfirmed,
  runtimeUnavailable,
  unsupportedLayout,
}

class ManagedConnectionException implements Exception {
  const new(this.code);
  final ManagedConnectionError code;
  @override
  String toString() => 'ManagedConnectionException(${code.name})';
}

class ManagedXrayConnection {
  const new({
    required this.id,
    required this.serverId,
    required this.name,
    required this.typeId,
    required this.port,
    required this.createdAt,
    required this.updatedAt,
    this.status = ManagedConnectionStatus.unknown,
    this.visible = true,
  });
  final String id;
  final int serverId;
  final String name;
  final String typeId;
  final int port;
  final DateTime createdAt;
  final DateTime updatedAt;
  final ManagedConnectionStatus status;
  final bool visible;
  String get tag => 'freely-$id';
  ManagedXrayConnection withStatus(ManagedConnectionStatus next) =>
      ManagedXrayConnection(
        id: id,
        serverId: serverId,
        name: name,
        typeId: typeId,
        port: port,
        createdAt: createdAt,
        updatedAt: updatedAt,
        status: next,
        visible: visible,
      );
  ManagedXrayConnection withVisible({required bool visible}) =>
      ManagedXrayConnection(
        id: id,
        serverId: serverId,
        name: name,
        typeId: typeId,
        port: port,
        createdAt: createdAt,
        updatedAt: updatedAt,
        status: status,
        visible: visible,
      );
}

class ConnectionTypeDescriptor {
  const new({required this.id, required this.label});
  final String id;
  final String label;
}

abstract class ConnectionDraft {
  const new();
}

class PreparedConnection {
  const new({
    required this.port,
    required this.payloadVersion,
    required this.payload,
    required this.inbound,
  });
  final int port;
  final int payloadVersion;
  final String payload;
  final Map<String, Object?> inbound;
  @override
  String toString() => 'PreparedConnection(port: $port)';
}

abstract interface class ConnectionTypeHandler {
  ConnectionTypeDescriptor get descriptor;
  Future<PreparedConnection> prepare(
    ConnectionDraft draft, {
    required String tag,
    required SshCommandExecutor executor,
    required String serverAddress,
    String? sudoPassword,
  });
  PreparedConnection decode(int version, String payload, {required String tag});
  ConnectionDraft editDraft(PreparedConnection previous);
  Future<PreparedConnection> prepareEdit(
    ConnectionDraft draft, {
    required PreparedConnection previous,
    required String tag,
    required SshCommandExecutor executor,
    required String serverAddress,
    required int mainPid,
    String? sudoPassword,
  });
  Future<bool> ready(
    SshCommandExecutor executor,
    PreparedConnection prepared, {
    required int mainPid,
    bool privileged = false,
    String? sudoPassword,
  });
}

class ManagedConnectionUser {
  const new({required this.id, required this.name});
  final String id;
  final String name;
  @override
  String toString() => 'ManagedConnectionUser($id)';
}

abstract interface class ConnectionUserHandler {
  List<ManagedConnectionUser> users(PreparedConnection previous);
  PreparedConnection addUser(
    PreparedConnection previous, {
    required String tag,
    required String id,
    required String name,
  });
  PreparedConnection deleteUser(
    PreparedConnection previous, {
    required String tag,
    required String userId,
  });
  String exportUser(
    PreparedConnection previous, {
    required String userId,
    required String serverAddress,
  });
}

class ConnectionIntent {
  const new({
    required this.connection,
    required this.payloadVersion,
    required this.payload,
    required this.serverRevision,
    required this.serverIdentity,
  });
  final ManagedXrayConnection connection;
  final int payloadVersion;
  final String payload;
  final DateTime serverRevision;
  final String serverIdentity;
  @override
  String toString() => 'ConnectionIntent(${connection.id})';
}

class ConnectionPendingOperation {
  const new({
    required this.operationId,
    required this.kind,
    required this.original,
    required this.serverRevision,
    required this.serverIdentity,
    this.candidate,
    this.localOnly = false,
  });
  final String operationId;
  final ManagedConnectionOperationKind kind;
  final ConnectionIntent original;
  final ConnectionIntent? candidate;
  final bool localOnly;
  final DateTime serverRevision;
  final String serverIdentity;
  @override
  String toString() => 'ConnectionPendingOperation($operationId, ${kind.name})';
}

abstract interface class ManagedConnectionRepository {
  Future<List<ManagedXrayConnection>> list(int serverId);
  Future<ConnectionIntent> read(String id);
  Future<void> saveIntent(ConnectionIntent intent);
  Future<void> setStatus(String id, ManagedConnectionStatus status);
  Future<void> setVisible(String id, {required bool visible});
  Future<ConnectionPendingOperation?> pending(String id);
  Future<void> beginOperation(ConnectionPendingOperation operation);
  Future<void> commitOperation(
    String operationId, {
    required DateTime serverRevision,
    required String serverIdentity,
  });
  Future<void> rejectOperation(
    String operationId, {
    required DateTime serverRevision,
    required String serverIdentity,
  });
  Future<void> close();
}
