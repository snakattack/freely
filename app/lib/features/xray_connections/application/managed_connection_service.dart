import 'dart:math';

import 'package:freely/core/ssh/ssh_command_executor.dart';
import 'package:freely/features/xray/domain/xray_runtime.dart';
import 'package:freely/features/xray_connections/domain/managed_connection.dart';

class ManagedConnectionService {
  const new({
    required this.repository,
    required this.runtime,
    required this.executor,
    required this.handlers,
  });
  final ManagedConnectionRepository repository;
  final XrayRuntime runtime;
  final SshCommandExecutor executor;
  final List<ConnectionTypeHandler> handlers;
  ConnectionTypeHandler _handler(String typeId) =>
      handlers.where((h) => h.descriptor.id == typeId).firstOrNull ??
      (throw const ManagedConnectionException(
        ManagedConnectionError.unsupportedType,
      ));
  static String _id() => List<int>.generate(
    16,
    (_) => Random.secure().nextInt(256),
  ).map((v) => v.toRadixString(16).padLeft(2, '0')).join();
  Future<ManagedXrayConnection> create({
    required int serverId,
    required DateTime serverRevision,
    required String serverIdentity,
    required String serverAddress,
    required String name,
    required String typeId,
    required ConnectionDraft draft,
    required void Function(ConnectionCreationStage) progress,
    String? sudoPassword,
  }) async {
    if (name.trim().isEmpty ||
        name.trim().length > 120 ||
        name.contains(RegExp(r'[\x00-\x1f\x7f-\x9f]'))) {
      throw const ManagedConnectionException(
        ManagedConnectionError.invalidName,
      );
    }
    await _settle(serverId, serverRevision, serverIdentity, sudoPassword);
    final records = await repository.list(serverId);
    for (final record in records.where(
      (c) =>
          c.status == ManagedConnectionStatus.creating ||
          c.status == ManagedConnectionStatus.unknown,
    )) {
      final reconciled = await inspectRecord(
        record,
        serverRevision: serverRevision,
        serverIdentity: serverIdentity,
        privileged: true,
        sudoPassword: sudoPassword,
      );
      if (reconciled.status == ManagedConnectionStatus.unknown) {
        throw const ManagedConnectionException(
          ManagedConnectionError.unconfirmed,
        );
      }
    }
    progress(ConnectionCreationStage.checking);
    await runtime.inspect(privileged: true, sudoPassword: sudoPassword);
    final handler = _handler(typeId);
    final id = _id();
    progress(ConnectionCreationStage.preparing);
    final prepared = await handler.prepare(
      draft,
      tag: 'freely-$id',
      executor: executor,
      serverAddress: serverAddress,
      sudoPassword: sudoPassword,
    );
    final now = DateTime.now().toUtc();
    final metadata = ManagedXrayConnection(
      id: id,
      serverId: serverId,
      name: name.trim(),
      typeId: typeId,
      port: prepared.port,
      createdAt: now,
      updatedAt: now,
      status: ManagedConnectionStatus.creating,
      visible: false,
    );
    progress(ConnectionCreationStage.saving);
    await repository.saveIntent(
      ConnectionIntent(
        connection: metadata,
        payloadVersion: prepared.payloadVersion,
        payload: prepared.payload,
        serverRevision: serverRevision,
        serverIdentity: serverIdentity,
      ),
    );
    var submitted = false;
    try {
      final snapshot = await runtime.inspect(
        privileged: true,
        sudoPassword: sudoPassword,
      );
      progress(ConnectionCreationStage.validating);
      final candidate = runtime.merge(
        snapshot,
        XrayInboundArtifact(tag: metadata.tag, inbound: prepared.inbound),
      );
      progress(ConnectionCreationStage.applying);
      submitted = true;
      final result = await runtime.apply(
        snapshot,
        candidate,
        operationId: id,
        sudoPassword: sudoPassword,
        verifyReadiness: () async {
          progress(ConnectionCreationStage.confirming);
          final current = await runtime.inspect(
            privileged: true,
            sudoPassword: sudoPassword,
          );
          return await handler.ready(
            executor,
            prepared,
            mainPid: current.mainPid,
            privileged: true,
            sudoPassword: sudoPassword,
          );
        },
      );
      final status = switch (result.status) {
        XrayRuntimeApplyStatus.applied ||
        XrayRuntimeApplyStatus.alreadyPresent =>
          ManagedConnectionStatus.configured,
        XrayRuntimeApplyStatus.recovered ||
        XrayRuntimeApplyStatus.rejected => ManagedConnectionStatus.error,
        XrayRuntimeApplyStatus.unconfirmed => ManagedConnectionStatus.unknown,
      };
      await repository.setStatus(id, status);
      if (status == ManagedConnectionStatus.configured) {
        await repository.setVisible(id, visible: true);
      }
      return metadata
          .withStatus(status)
          .withVisible(visible: status == ManagedConnectionStatus.configured);
    } on Object catch (error) {
      final safelyRejected =
          error is XrayRuntimeException &&
          {
            XrayRuntimeError.validationFailed,
            XrayRuntimeError.configurationConflict,
            XrayRuntimeError.permissionDenied,
            XrayRuntimeError.missingCore,
            XrayRuntimeError.unsupportedVersion,
            XrayRuntimeError.unsupportedLayout,
            XrayRuntimeError.invalidConfiguration,
            XrayRuntimeError.busy,
          }.contains(error.code);
      try {
        await repository.setStatus(
          id,
          submitted && !safelyRejected
              ? ManagedConnectionStatus.unknown
              : ManagedConnectionStatus.error,
        );
      } on Object {
        throw const ManagedConnectionException(
          ManagedConnectionError.unconfirmed,
        );
      }
      rethrow;
    }
  }

  Future<ManagedXrayConnection> inspectRecord(
    ManagedXrayConnection record, {
    required DateTime serverRevision,
    required String serverIdentity,
    bool privileged = false,
    String? sudoPassword,
  }) async {
    ManagedConnectionStatus status;
    try {
      final pending = await repository.pending(record.id);
      if (pending != null) {
        final resolution = await _reconcilePending(
          pending,
          serverRevision: serverRevision,
          serverIdentity: serverIdentity,
          privileged: privileged,
          sudoPassword: sudoPassword,
        );
        if (resolution.deleted) return record.withVisible(visible: false);
        if (!resolution.settled) {
          await repository.setStatus(
            record.id,
            ManagedConnectionStatus.unknown,
          );
          return record.withStatus(ManagedConnectionStatus.unknown);
        }
        return await inspectRecord(
          (await repository.read(record.id)).connection,
          serverRevision: serverRevision,
          serverIdentity: serverIdentity,
          privileged: privileged,
          sudoPassword: sudoPassword,
        );
      }
      final handler = _handler(record.typeId);
      final intent = await repository.read(record.id);
      if (intent.serverIdentity != serverIdentity) {
        await repository.setStatus(record.id, ManagedConnectionStatus.unknown);
        return record.withStatus(ManagedConnectionStatus.unknown);
      }
      final prepared = handler.decode(
        intent.payloadVersion,
        intent.payload,
        tag: record.tag,
      );
      final snapshot = await runtime.inspect(
        privileged: privileged,
        sudoPassword: sudoPassword,
      );
      final candidate = runtime.merge(
        snapshot,
        XrayInboundArtifact(tag: record.tag, inbound: prepared.inbound),
      );
      if (!candidate.alreadyPresent) {
        final current = await runtime.inspect(
          privileged: privileged,
          sudoPassword: sudoPassword,
        );
        if (_stable(snapshot, current) &&
            !runtime
                .merge(
                  current,
                  XrayInboundArtifact(
                    tag: record.tag,
                    inbound: prepared.inbound,
                  ),
                )
                .alreadyPresent) {
          await repository.setVisible(record.id, visible: false);
        }
      } else if (!record.visible) {
        final receipt = await runtime.reconcile(
          record.id,
          privileged: privileged,
          sudoPassword: sudoPassword,
        );
        if (receipt.status != XrayRuntimeApplyStatus.applied) {
          final pendingStatus =
              receipt.status == XrayRuntimeApplyStatus.recovered ||
                  receipt.status == XrayRuntimeApplyStatus.rejected
              ? ManagedConnectionStatus.error
              : ManagedConnectionStatus.unknown;
          await repository.setStatus(record.id, pendingStatus);
          return record.withStatus(pendingStatus);
        }
        await repository.setVisible(record.id, visible: true);
      }
      if (!candidate.alreadyPresent &&
          record.status == ManagedConnectionStatus.error) {
        status = ManagedConnectionStatus.error;
      } else if (!candidate.alreadyPresent) {
        final receipt = await runtime.reconcile(
          record.id,
          privileged: privileged,
          sudoPassword: sudoPassword,
        );
        status =
            (receipt.status == XrayRuntimeApplyStatus.recovered ||
                receipt.status == XrayRuntimeApplyStatus.rejected)
            ? ManagedConnectionStatus.error
            : ManagedConnectionStatus.unknown;
      } else {
        final ready =
            snapshot.active &&
            await handler.ready(
              executor,
              prepared,
              mainPid: snapshot.mainPid,
              privileged: privileged,
              sudoPassword: sudoPassword,
            );
        final current = await runtime.inspect(
          privileged: privileged,
          sudoPassword: sudoPassword,
        );
        final stable =
            current.digest == snapshot.digest &&
            current.serviceIdentity == snapshot.serviceIdentity &&
            current.mainPid == snapshot.mainPid &&
            current.active == snapshot.active;
        status = !stable
            ? ManagedConnectionStatus.unknown
            : ready
            ? ManagedConnectionStatus.configured
            : ManagedConnectionStatus.inactive;
      }
    } on ManagedConnectionException catch (error) {
      status =
          error.code == ManagedConnectionError.unsupportedType ||
              error.code == ManagedConnectionError.unsupportedPayload
          ? ManagedConnectionStatus.unsupported
          : ManagedConnectionStatus.unknown;
    } on XrayRuntimeException catch (error) {
      status = switch (error.code) {
        XrayRuntimeError.missingCore => ManagedConnectionStatus.coreAbsent,
        XrayRuntimeError.configurationConflict => ManagedConnectionStatus.error,
        _ => ManagedConnectionStatus.unknown,
      };
    } on Object {
      status = ManagedConnectionStatus.unknown;
    }
    await repository.setStatus(record.id, status);
    return (await repository.read(record.id)).connection.withStatus(status);
  }

  static bool _stable(XrayRuntimeSnapshot first, XrayRuntimeSnapshot last) =>
      first.digest == last.digest &&
      first.serviceIdentity == last.serviceIdentity &&
      first.mainPid == last.mainPid &&
      first.active == last.active;

  static void _name(String name) {
    if (name.trim().isEmpty ||
        name.trim().length > 120 ||
        name.contains(RegExp(r'[\x00-\x1f\x7f-\x9f]'))) {
      throw const ManagedConnectionException(
        ManagedConnectionError.invalidName,
      );
    }
  }

  Future<({String name, String typeId, ConnectionDraft draft})> editDraft(
    String id,
  ) async {
    final intent = await repository.read(id);
    final handler = _handler(intent.connection.typeId);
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
  }

  Future<void> _settle(
    int serverId,
    DateTime revision,
    String identity,
    String? password,
  ) async {
    for (final record in await repository.list(serverId)) {
      final pending = await repository.pending(record.id);
      if (pending == null) continue;
      final result = await _reconcilePending(
        pending,
        serverRevision: revision,
        serverIdentity: identity,
        privileged: true,
        sudoPassword: password,
      );
      if (!result.settled) {
        throw const ManagedConnectionException(
          ManagedConnectionError.unconfirmed,
        );
      }
    }
  }

  Future<bool> update({
    required String id,
    required DateTime serverRevision,
    required String serverIdentity,
    required String serverAddress,
    required String name,
    required ConnectionDraft draft,
    required void Function(ConnectionCreationStage) progress,
    String? sudoPassword,
  }) async {
    _name(name);
    final initial = await repository.read(id);
    await _settle(
      initial.connection.serverId,
      serverRevision,
      serverIdentity,
      sudoPassword,
    );
    await _guardUnconfirmed(
      initial.connection.serverId,
      serverRevision,
      serverIdentity,
      sudoPassword,
    );
    final original = await repository.read(id);
    if (original.serverIdentity != serverIdentity ||
        !original.connection.visible) {
      throw const ManagedConnectionException(ManagedConnectionError.conflict);
    }
    progress(ConnectionCreationStage.checking);
    final snapshot = await runtime.inspect(
      privileged: true,
      sudoPassword: sudoPassword,
    );
    if (!snapshot.active) {
      throw const ManagedConnectionException(
        ManagedConnectionError.runtimeUnavailable,
      );
    }
    final handler = _handler(original.connection.typeId);
    final previous = handler.decode(
      original.payloadVersion,
      original.payload,
      tag: original.connection.tag,
    );
    final matched = runtime.merge(
      snapshot,
      XrayInboundArtifact(
        tag: original.connection.tag,
        inbound: previous.inbound,
      ),
    );
    if (!matched.alreadyPresent) {
      throw const ManagedConnectionException(ManagedConnectionError.conflict);
    }
    progress(ConnectionCreationStage.preparing);
    final prepared = await handler.prepareEdit(
      draft,
      previous: previous,
      tag: original.connection.tag,
      executor: executor,
      serverAddress: serverAddress,
      mainPid: snapshot.mainPid,
      sudoPassword: sudoPassword,
    );
    final c = original.connection;
    final candidate = ConnectionIntent(
      connection: ManagedXrayConnection(
        id: c.id,
        serverId: c.serverId,
        name: name.trim(),
        typeId: c.typeId,
        port: prepared.port,
        createdAt: c.createdAt,
        updatedAt: DateTime.now().toUtc(),
        visible: c.visible,
      ),
      payloadVersion: prepared.payloadVersion,
      payload: prepared.payload,
      serverRevision: serverRevision,
      serverIdentity: serverIdentity,
    );
    return await _change(
      ConnectionPendingOperation(
        operationId: _id(),
        kind: ManagedConnectionOperationKind.update,
        original: original,
        candidate: candidate,
        serverRevision: serverRevision,
        serverIdentity: serverIdentity,
      ),
      previous,
      prepared,
      handler,
      progress,
      sudoPassword,
    );
  }

  Future<List<ManagedConnectionUser>> users(String id) async {
    final intent = await repository.read(id);
    final handler = _handler(intent.connection.typeId);
    if (handler is! ConnectionUserHandler) {
      return const [];
    }
    return (handler as ConnectionUserHandler).users(
      handler.decode(
        intent.payloadVersion,
        intent.payload,
        tag: intent.connection.tag,
      ),
    );
  }

  Future<bool> changeUser({
    required String id,
    required DateTime serverRevision,
    required String serverIdentity,
    required void Function(ConnectionCreationStage) progress,
    String? name,
    String? userId,
    String? sudoPassword,
  }) async {
    if (name != null) {
      _name(name);
    }
    if (await repository.pending(id) != null) {
      throw const ManagedConnectionException(
        ManagedConnectionError.unconfirmed,
      );
    }
    final initial = await repository.read(id);
    await _settle(
      initial.connection.serverId,
      serverRevision,
      serverIdentity,
      sudoPassword,
    );
    await _guardUnconfirmed(
      initial.connection.serverId,
      serverRevision,
      serverIdentity,
      sudoPassword,
    );
    final original = await repository.read(id);
    if (original.serverIdentity != serverIdentity ||
        !original.connection.visible) {
      throw const ManagedConnectionException(ManagedConnectionError.conflict);
    }
    final handler = _handler(original.connection.typeId);
    if (handler is! ConnectionUserHandler) {
      throw const ManagedConnectionException(
        ManagedConnectionError.unsupportedType,
      );
    }
    progress(ConnectionCreationStage.checking);
    final previous = handler.decode(
      original.payloadVersion,
      original.payload,
      tag: original.connection.tag,
    );
    final snapshot = await runtime.inspect(
      privileged: true,
      sudoPassword: sudoPassword,
    );
    if (!snapshot.active) {
      throw const ManagedConnectionException(
        ManagedConnectionError.runtimeUnavailable,
      );
    }
    if (!runtime
        .merge(
          snapshot,
          XrayInboundArtifact(
            tag: original.connection.tag,
            inbound: previous.inbound,
          ),
        )
        .alreadyPresent) {
      throw const ManagedConnectionException(ManagedConnectionError.conflict);
    }
    progress(ConnectionCreationStage.preparing);
    final usersHandler = handler as ConnectionUserHandler;
    final prepared = name != null
        ? usersHandler.addUser(
            previous,
            tag: original.connection.tag,
            id: _id(),
            name: name,
          )
        : usersHandler.deleteUser(
            previous,
            tag: original.connection.tag,
            userId: userId!,
          );
    final c = original.connection;
    final candidate = ConnectionIntent(
      connection: ManagedXrayConnection(
        id: c.id,
        serverId: c.serverId,
        name: c.name,
        typeId: c.typeId,
        port: c.port,
        createdAt: c.createdAt,
        updatedAt: DateTime.now().toUtc(),
        visible: c.visible,
      ),
      payloadVersion: prepared.payloadVersion,
      payload: prepared.payload,
      serverRevision: serverRevision,
      serverIdentity: serverIdentity,
    );
    return await _change(
      ConnectionPendingOperation(
        operationId: _id(),
        kind: ManagedConnectionOperationKind.update,
        original: original,
        candidate: candidate,
        serverRevision: serverRevision,
        serverIdentity: serverIdentity,
      ),
      previous,
      prepared,
      handler,
      progress,
      sudoPassword,
    );
  }

  Future<void> _guardPendingExport(int serverId) async {
    for (final connection in await repository.list(serverId)) {
      if (!connection.visible &&
              (connection.status == ManagedConnectionStatus.creating ||
                  connection.status == ManagedConnectionStatus.unknown) ||
          await repository.pending(connection.id) != null) {
        throw const ManagedConnectionException(
          ManagedConnectionError.unconfirmed,
        );
      }
    }
  }

  Future<String> exportUser({
    required String id,
    required String userId,
    required String serverIdentity,
    required String serverAddress,
    String? sudoPassword,
  }) async {
    if (await repository.pending(id) != null) {
      throw const ManagedConnectionException(
        ManagedConnectionError.unconfirmed,
      );
    }
    final intent = await repository.read(id);
    if (!intent.connection.visible || intent.serverIdentity != serverIdentity) {
      throw const ManagedConnectionException(ManagedConnectionError.conflict);
    }
    await _guardPendingExport(intent.connection.serverId);
    final handler = _handler(intent.connection.typeId);
    if (handler is! ConnectionUserHandler) {
      throw const ManagedConnectionException(
        ManagedConnectionError.unsupportedType,
      );
    }
    final prepared = handler.decode(
      intent.payloadVersion,
      intent.payload,
      tag: intent.connection.tag,
    );
    final snapshot = await runtime.inspect(
      privileged: true,
      sudoPassword: sudoPassword,
    );
    if (!runtime
        .merge(
          snapshot,
          XrayInboundArtifact(
            tag: intent.connection.tag,
            inbound: prepared.inbound,
          ),
        )
        .alreadyPresent) {
      throw const ManagedConnectionException(ManagedConnectionError.conflict);
    }
    if (await repository.pending(id) != null) {
      throw const ManagedConnectionException(
        ManagedConnectionError.unconfirmed,
      );
    }
    await _guardPendingExport(intent.connection.serverId);
    return (handler as ConnectionUserHandler).exportUser(
      prepared,
      userId: userId,
      serverAddress: serverAddress,
    );
  }

  Future<void> _guardUnconfirmed(
    int serverId,
    DateTime revision,
    String identity,
    String? password, {
    String? excludedId,
  }) async {
    for (final record in await repository.list(serverId)) {
      if (record.id == excludedId) continue;
      if (record.status != ManagedConnectionStatus.unknown &&
          record.status != ManagedConnectionStatus.creating) {
        continue;
      }
      final current = await inspectRecord(
        record,
        serverRevision: revision,
        serverIdentity: identity,
        privileged: true,
        sudoPassword: password,
      );
      if (current.status == ManagedConnectionStatus.unknown) {
        throw const ManagedConnectionException(
          ManagedConnectionError.unconfirmed,
        );
      }
    }
  }

  Future<bool> delete({
    required String id,
    required DateTime serverRevision,
    required String serverIdentity,
    required void Function(ConnectionCreationStage) progress,
    String? sudoPassword,
  }) async {
    final initial = await repository.read(id);
    await _settle(
      initial.connection.serverId,
      serverRevision,
      serverIdentity,
      sudoPassword,
    );
    final original = await repository.read(id);
    if (original.serverIdentity != serverIdentity) {
      throw const ManagedConnectionException(ManagedConnectionError.conflict);
    }
    progress(ConnectionCreationStage.checking);
    final handler = _handler(original.connection.typeId);
    final previous = handler.decode(
      original.payloadVersion,
      original.payload,
      tag: original.connection.tag,
    );
    final snapshot = await runtime.inspect(
      privileged: true,
      sudoPassword: sudoPassword,
    );
    final removal = runtime.remove(
      snapshot,
      expected: XrayInboundArtifact(
        tag: original.connection.tag,
        inbound: previous.inbound,
      ),
    );
    await _guardUnconfirmed(
      original.connection.serverId,
      serverRevision,
      serverIdentity,
      sudoPassword,
      excludedId: removal.alreadyPresent ? id : null,
    );
    return await _change(
      ConnectionPendingOperation(
        operationId: _id(),
        kind: ManagedConnectionOperationKind.delete,
        original: original,
        serverRevision: serverRevision,
        serverIdentity: serverIdentity,
        localOnly: removal.alreadyPresent,
      ),
      previous,
      null,
      handler,
      progress,
      sudoPassword,
    );
  }

  Future<bool> _change(
    ConnectionPendingOperation request,
    PreparedConnection previous,
    PreparedConnection? next,
    ConnectionTypeHandler handler,
    void Function(ConnectionCreationStage) progress,
    String? password,
  ) async {
    final initial = await runtime.inspect(
      privileged: true,
      sudoPassword: password,
    );
    final originalArtifact = XrayInboundArtifact(
      tag: request.original.connection.tag,
      inbound: previous.inbound,
    );
    final initialCandidate = next == null
        ? runtime.remove(initial, expected: originalArtifact)
        : runtime.replace(
            initial,
            expected: originalArtifact,
            replacement: XrayInboundArtifact(
              tag: originalArtifact.tag,
              inbound: next.inbound,
            ),
          );
    final operation = ConnectionPendingOperation(
      operationId: request.operationId,
      kind: request.kind,
      original: request.original,
      candidate: request.candidate,
      serverRevision: request.serverRevision,
      serverIdentity: request.serverIdentity,
      localOnly: initialCandidate.alreadyPresent,
    );
    progress(ConnectionCreationStage.saving);
    await repository.beginOperation(operation);
    var submitted = false;
    var completing = false;
    try {
      final snapshot = await runtime.inspect(
        privileged: true,
        sudoPassword: password,
      );
      final expected = XrayInboundArtifact(
        tag: operation.original.connection.tag,
        inbound: previous.inbound,
      );
      final candidate = next == null
          ? runtime.remove(snapshot, expected: expected)
          : runtime.replace(
              snapshot,
              expected: expected,
              replacement: XrayInboundArtifact(
                tag: expected.tag,
                inbound: next.inbound,
              ),
            );
      if (operation.localOnly != candidate.alreadyPresent) {
        throw const ManagedConnectionException(ManagedConnectionError.conflict);
      }
      if (operation.localOnly) {
        if (next != null &&
            (!snapshot.active ||
                !await handler.ready(
                  executor,
                  next,
                  mainPid: snapshot.mainPid,
                  privileged: true,
                  sudoPassword: password,
                ))) {
          throw const ManagedConnectionException(
            ManagedConnectionError.runtimeUnavailable,
          );
        }
        final current = await runtime.inspect(
          privileged: true,
          sudoPassword: password,
        );
        final unchanged = next == null
            ? runtime.remove(current, expected: expected).alreadyPresent
            : runtime
                  .replace(
                    current,
                    expected: expected,
                    replacement: XrayInboundArtifact(
                      tag: expected.tag,
                      inbound: next.inbound,
                    ),
                  )
                  .alreadyPresent;
        if (!_stable(snapshot, current) || !unchanged) {
          throw const ManagedConnectionException(
            ManagedConnectionError.conflict,
          );
        }
        completing = true;
        await repository.commitOperation(
          operation.operationId,
          serverRevision: operation.serverRevision,
          serverIdentity: operation.serverIdentity,
        );
        return true;
      }
      if (!snapshot.active) {
        throw const ManagedConnectionException(
          ManagedConnectionError.runtimeUnavailable,
        );
      }
      progress(ConnectionCreationStage.validating);
      progress(ConnectionCreationStage.applying);
      submitted = true;
      final result = await runtime.apply(
        snapshot,
        candidate,
        operationId: operation.operationId,
        sudoPassword: password,
        verifyReadiness: () async {
          progress(ConnectionCreationStage.confirming);
          final current = await runtime.inspect(
            privileged: true,
            sudoPassword: password,
          );
          if (next == null) {
            if (!runtime.remove(current, expected: expected).alreadyPresent) {
              return false;
            }
            return !await handler.ready(
              executor,
              previous,
              mainPid: current.mainPid,
              privileged: true,
              sudoPassword: password,
            );
          }
          return await handler.ready(
            executor,
            next,
            mainPid: current.mainPid,
            privileged: true,
            sudoPassword: password,
          );
        },
      );
      if (result.status == XrayRuntimeApplyStatus.applied ||
          result.status == XrayRuntimeApplyStatus.alreadyPresent) {
        completing = true;
        await repository.commitOperation(
          operation.operationId,
          serverRevision: operation.serverRevision,
          serverIdentity: operation.serverIdentity,
        );
        return true;
      }
      if (result.status == XrayRuntimeApplyStatus.recovered ||
          result.status == XrayRuntimeApplyStatus.rejected) {
        await repository.setStatus(
          operation.original.connection.id,
          ManagedConnectionStatus.unknown,
        );
        await repository.rejectOperation(
          operation.operationId,
          serverRevision: operation.serverRevision,
          serverIdentity: operation.serverIdentity,
        );
        return false;
      }
      await repository.setStatus(
        operation.original.connection.id,
        ManagedConnectionStatus.unknown,
      );
      throw const ManagedConnectionException(
        ManagedConnectionError.unconfirmed,
      );
    } on Object catch (error) {
      final rejected =
          !completing &&
          (!submitted ||
              error is XrayRuntimeException &&
                  {
                    XrayRuntimeError.validationFailed,
                    XrayRuntimeError.configurationConflict,
                    XrayRuntimeError.permissionDenied,
                    XrayRuntimeError.missingCore,
                    XrayRuntimeError.unsupportedVersion,
                    XrayRuntimeError.unsupportedLayout,
                    XrayRuntimeError.invalidConfiguration,
                    XrayRuntimeError.busy,
                  }.contains(error.code));
      if (rejected) {
        await repository.rejectOperation(
          operation.operationId,
          serverRevision: operation.serverRevision,
          serverIdentity: operation.serverIdentity,
        );
      } else {
        await repository.setStatus(
          operation.original.connection.id,
          ManagedConnectionStatus.unknown,
        );
      }
      rethrow;
    }
  }

  Future<({bool settled, bool deleted})> _reconcilePending(
    ConnectionPendingOperation operation, {
    required DateTime serverRevision,
    required String serverIdentity,
    required bool privileged,
    String? sudoPassword,
  }) async {
    if (operation.serverIdentity != serverIdentity) {
      return (settled: false, deleted: false);
    }
    final receipt = await runtime.reconcile(
      operation.operationId,
      privileged: privileged,
      sudoPassword: sudoPassword,
    );
    final original = operation.original;
    final handler = _handler(original.connection.typeId);
    final previous = handler.decode(
      original.payloadVersion,
      original.payload,
      tag: original.connection.tag,
    );
    final snapshot = await runtime.inspect(
      privileged: privileged,
      sudoPassword: sudoPassword,
    );
    final expected = XrayInboundArtifact(
      tag: original.connection.tag,
      inbound: previous.inbound,
    );
    if (receipt.status == XrayRuntimeApplyStatus.recovered ||
        receipt.status == XrayRuntimeApplyStatus.rejected) {
      if (!runtime.merge(snapshot, expected).alreadyPresent) {
        return (settled: false, deleted: false);
      }
      final current = await runtime.inspect(
        privileged: privileged,
        sudoPassword: sudoPassword,
      );
      if (!_stable(snapshot, current)) return (settled: false, deleted: false);
      await repository.rejectOperation(
        operation.operationId,
        serverRevision: serverRevision,
        serverIdentity: serverIdentity,
      );
      return (settled: true, deleted: false);
    }
    final candidate = operation.candidate;
    if (candidate == null) {
      if (!operation.localOnly &&
          receipt.status != XrayRuntimeApplyStatus.applied) {
        return (settled: false, deleted: false);
      }
      if (!runtime.remove(snapshot, expected: expected).alreadyPresent) {
        return (settled: false, deleted: false);
      }
    } else {
      if (!operation.localOnly &&
          receipt.status != XrayRuntimeApplyStatus.applied) {
        return (settled: false, deleted: false);
      }
      final prepared = handler.decode(
        candidate.payloadVersion,
        candidate.payload,
        tag: original.connection.tag,
      );
      if (!runtime
              .replace(
                snapshot,
                expected: expected,
                replacement: XrayInboundArtifact(
                  tag: expected.tag,
                  inbound: prepared.inbound,
                ),
              )
              .alreadyPresent ||
          !snapshot.active ||
          !await handler.ready(
            executor,
            prepared,
            mainPid: snapshot.mainPid,
            privileged: privileged,
            sudoPassword: sudoPassword,
          )) {
        return (settled: false, deleted: false);
      }
    }
    final current = await runtime.inspect(
      privileged: privileged,
      sudoPassword: sudoPassword,
    );
    if (!_stable(snapshot, current)) return (settled: false, deleted: false);
    await repository.commitOperation(
      operation.operationId,
      serverRevision: serverRevision,
      serverIdentity: serverIdentity,
    );
    return (settled: true, deleted: candidate == null);
  }
}
