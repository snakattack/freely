import 'package:freely/features/xray_connections/domain/managed_connection.dart';

class EmptyManagedConnectionRepository implements ManagedConnectionRepository {
  const new();
  @override
  Future<List<ManagedXrayConnection>> list(int serverId) async => const [];
  @override
  Future<void> close() async {}
  @override
  Future<ConnectionIntent> read(String id) async =>
      throw StateError('No intent');
  @override
  Future<void> saveIntent(ConnectionIntent intent) async =>
      throw StateError('Read-only fixture');
  @override
  Future<void> setStatus(String id, ManagedConnectionStatus status) async =>
      throw StateError('Read-only fixture');
  @override
  Future<ConnectionPendingOperation?> pending(String id) async => null;
  @override
  Future<void> setVisible(String id, {required bool visible}) async =>
      throw StateError('Read-only fixture');
  @override
  Future<void> beginOperation(ConnectionPendingOperation operation) async =>
      throw StateError('Read-only fixture');
  @override
  Future<void> commitOperation(
    String operationId, {
    required DateTime serverRevision,
    required String serverIdentity,
  }) async => throw StateError('Read-only fixture');
  @override
  Future<void> rejectOperation(
    String operationId, {
    required DateTime serverRevision,
    required String serverIdentity,
  }) async => throw StateError('Read-only fixture');
}
