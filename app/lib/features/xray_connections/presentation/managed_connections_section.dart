import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/features/servers/application/server_connection_controller.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/presentation/server_connection_message.dart';
import 'package:freely/features/xray/application/xray_controller.dart';
import 'package:freely/features/xray/domain/xray_deployment.dart';
import 'package:freely/features/xray_connections/application/managed_connections_controller.dart';
import 'package:freely/features/xray_connections/domain/managed_connection.dart';
import 'package:freely/features/xray_connections/presentation/connection_editor_dialog.dart';
import 'package:freely/features/xray_connections/presentation/connection_form.dart';
import 'package:freely/features/xray_connections/presentation/connection_form_field.dart';
import 'package:freely/features/xray_connections/presentation/inbound_user_dialogs.dart';

String managedConnectionMessage(
  BuildContext context,
  ManagedConnectionError error,
) {
  final l10n = context.l10n;
  return switch (error) {
    ManagedConnectionError.sudoRequired => l10n.connectionSudoRequired,
    ManagedConnectionError.invalidName => l10n.connectionInvalidName,
    ManagedConnectionError.invalidPort => l10n.connectionInvalidPort,
    ManagedConnectionError.portBusy => l10n.connectionPortBusy,
    ManagedConnectionError.invalidTarget => l10n.connectionInvalidTarget,
    ManagedConnectionError.targetUnavailable =>
      l10n.connectionTargetUnavailable,
    ManagedConnectionError.targetToolUnavailable =>
      l10n.connectionToolUnavailable,
    ManagedConnectionError.unconfirmed => l10n.connectionUnconfirmed,
    ManagedConnectionError.conflict => l10n.connectionConflict,
    ManagedConnectionError.storage => l10n.connectionStorageFailure,
    ManagedConnectionError.unsupportedLayout =>
      l10n.connectionUnsupportedLayout,
    ManagedConnectionError.unsupportedType ||
    ManagedConnectionError.unsupportedPayload => l10n.connectionUnsupported,
    _ => l10n.connectionSafeFailure,
  };
}

String _status(BuildContext context, ManagedConnectionStatus status) {
  final l10n = context.l10n;
  return switch (status) {
    ManagedConnectionStatus.creating => l10n.connectionCreating,
    ManagedConnectionStatus.configured => l10n.connectionConfigured,
    ManagedConnectionStatus.inactive => l10n.connectionInactive,
    ManagedConnectionStatus.error => l10n.connectionError,
    ManagedConnectionStatus.unknown => l10n.connectionUnknown,
    ManagedConnectionStatus.coreAbsent => l10n.connectionCoreAbsent,
    ManagedConnectionStatus.unsupported => l10n.connectionUnsupported,
  };
}

String _progress(BuildContext context, ConnectionCreationStage stage) {
  final l10n = context.l10n;
  return switch (stage) {
    ConnectionCreationStage.checking => l10n.connectionChecking,
    ConnectionCreationStage.preparing => l10n.connectionPreparing,
    ConnectionCreationStage.saving => l10n.connectionSaving,
    ConnectionCreationStage.validating => l10n.connectionValidating,
    ConnectionCreationStage.applying => l10n.connectionApplying,
    ConnectionCreationStage.confirming => l10n.connectionConfirming,
  };
}

class ManagedConnectionsSection extends ConsumerStatefulWidget {
  const new({
    required this.server,
    this.blocked = false,
    this.onPromptChanged,
    super.key,
  });
  final Server server;
  final bool blocked;
  final ValueChanged<bool>? onPromptChanged;
  @override
  ConsumerState<ManagedConnectionsSection> createState() =>
      ManagedConnectionsSectionState();
}

enum _ConnectionAction { create, update, delete }

class ManagedConnectionsSectionState
    extends ConsumerState<ManagedConnectionsSection>
    with WidgetsBindingObserver {
  DialogRoute<void>? _editor;
  DialogRoute<({String? value})>? _confirmation;
  NavigatorState? _navigator;
  bool _opening = false;

  ServerConnectionTarget get _target =>
      (serverId: widget.server.id, updatedAt: widget.server.updatedAt);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(covariant ManagedConnectionsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.server.id != widget.server.id ||
        oldWidget.server.updatedAt != widget.server.updatedAt ||
        !oldWidget.blocked && widget.blocked) {
      cancelDialogs();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive &&
        defaultTargetPlatform == TargetPlatform.windows) {
      return;
    }
    if (state != AppLifecycleState.resumed) cancelDialogs();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    cancelDialogs();
    super.dispose();
  }

  bool _available() {
    if (!mounted || widget.blocked) return false;
    final connection = ref.read(serverConnectionControllerProvider(_target));
    final managed = ref.read(managedConnectionsControllerProvider(_target));
    final xray = ref.read(xrayControllerProvider(_target));
    return connection.connected &&
        !connection.busy &&
        !managed.busy &&
        !xray.busy &&
        xray.presence == XrayPresence.installed &&
        xray.version == supportedXrayVersion;
  }

  void openCreate() => unawaited(_openEditor());

  void cancelDialogs() {
    final navigator = _navigator;
    final editor = _editor;
    final confirmation = _confirmation;
    _editor = null;
    _confirmation = null;
    if (navigator == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!navigator.mounted) return;
      if (confirmation?.isActive == true) navigator.removeRoute(confirmation!);
      if (editor?.isActive == true) navigator.removeRoute(editor!);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _current(ServerConnectionTarget target, int generation) {
    if (!mounted || target != _target || widget.blocked) return false;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return (lifecycle == null || lifecycle == AppLifecycleState.resumed) &&
        generation ==
            ref
                .read(serverConnectionControllerProvider(target).notifier)
                .sessionGeneration &&
        _available();
  }

  Future<void> _openEditor([ManagedXrayConnection? record]) async {
    if (_opening || _editor != null || _confirmation != null || !_available()) {
      return;
    }
    final target = _target;
    final generation = ref
        .read(serverConnectionControllerProvider(target).notifier)
        .sessionGeneration;
    _opening = true;
    widget.onPromptChanged?.call(true);
    try {
      final controller = ref.read(
        managedConnectionsControllerProvider(target).notifier,
      );
      final initial = record == null
          ? null
          : await controller.editDraft(record.id);
      if (!mounted ||
          !_current(target, generation) ||
          record != null && initial == null) {
        return;
      }
      final navigator = Navigator.of(context, rootNavigator: true);
      late final DialogRoute<void> route;
      route = DialogRoute<void>(
        context: context,
        builder: (context) => ConnectionEditorDialog(
          server: widget.server,
          initialName: initial?.name,
          initialTypeId: initial?.typeId,
          initialDraft: initial?.draft,
          blocked: () => !mounted || widget.blocked,
          onClose: () {
            if (route.isActive) navigator.removeRoute(route);
          },
          onSubmit: (name, typeId, draft) => _mutate(
            record == null
                ? _ConnectionAction.create
                : _ConnectionAction.update,
            target: target,
            generation: generation,
            name: name,
            typeId: typeId,
            draft: draft,
            record: record,
          ),
        ),
      );
      _navigator = navigator;
      _editor = route;
      await navigator.push(route);
      if (identical(_editor, route)) _editor = null;
    } finally {
      _opening = false;
      if (mounted) widget.onPromptChanged?.call(false);
    }
  }

  List<ManagedXrayConnection> _userRecords({bool exporting = false}) {
    final state = ref.read(managedConnectionsControllerProvider(_target));
    if (state.error == ManagedConnectionError.unconfirmed ||
        state.refreshError == ManagedConnectionError.unconfirmed) {
      return const [];
    }
    final supported = ref
        .read(connectionHandlersProvider)
        .whereType<ConnectionUserHandler>()
        .map((handler) => (handler as ConnectionTypeHandler).descriptor.id)
        .toSet();
    return ref
        .read(managedConnectionsControllerProvider(_target))
        .records
        .where(
          (record) =>
              record.serverId == widget.server.id &&
              record.visible &&
              supported.contains(record.typeId) &&
              (record.status == ManagedConnectionStatus.configured ||
                  record.status == ManagedConnectionStatus.unknown ||
                  exporting &&
                      record.status == ManagedConnectionStatus.inactive),
        )
        .toList(growable: false);
  }

  Future<void> _openUserEditor() async {
    if (_opening || _editor != null || _confirmation != null || !_available()) {
      return;
    }
    final records = _userRecords();
    if (records.isEmpty) return;
    final target = _target;
    final generation = ref
        .read(serverConnectionControllerProvider(target).notifier)
        .sessionGeneration;
    _opening = true;
    widget.onPromptChanged?.call(true);
    try {
      final navigator = Navigator.of(context, rootNavigator: true);
      late final DialogRoute<void> route;
      route = DialogRoute<void>(
        context: context,
        builder: (_) => InboundUserEditorDialog(
          server: widget.server,
          records: records,
          available: () => _current(target, generation),
          onClose: () {
            if (route.isActive) navigator.removeRoute(route);
          },
          onSubmit: (id, name) => _mutateUser(target, generation, id, name),
        ),
      );
      _navigator = navigator;
      _editor = route;
      await navigator.push(route);
      if (identical(_editor, route)) _editor = null;
    } finally {
      _opening = false;
      if (mounted) widget.onPromptChanged?.call(false);
    }
  }

  Future<bool> _mutateUser(
    ServerConnectionTarget target,
    int generation,
    String connectionId,
    String name, {
    String? userId,
  }) async {
    if (_confirmation != null ||
        !_current(target, generation) ||
        userId != null && (_editor != null || _opening)) {
      return false;
    }
    final record = _userRecords()
        .where((record) => record.id == connectionId)
        .firstOrNull;
    if (record == null) return false;
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<({String? value})>(
      context: context,
      builder: (_) => InboundUserMutationPrompt(
        server: widget.server,
        connection: record,
        name: name,
        deleting: userId != null,
      ),
    );
    _navigator = navigator;
    _confirmation = route;
    if (userId != null) widget.onPromptChanged?.call(true);
    final confirmed = await navigator.push(route);
    final currentRoute = identical(_confirmation, route);
    if (currentRoute) _confirmation = null;
    if (mounted && userId != null) widget.onPromptChanged?.call(false);
    if (!currentRoute || confirmed == null || !_current(target, generation)) {
      return false;
    }
    final controller = ref.read(
      managedConnectionsControllerProvider(target).notifier,
    );
    return await (userId == null
        ? controller.addUser(connectionId, name, sudoPassword: confirmed.value)
        : controller.deleteUser(
            connectionId,
            userId,
            sudoPassword: confirmed.value,
          ));
  }

  Future<void> _exportUser(
    ManagedXrayConnection record,
    ManagedConnectionUser user,
  ) async {
    if (_opening || _editor != null || _confirmation != null || !_available()) {
      return;
    }
    final target = _target;
    final generation = ref
        .read(serverConnectionControllerProvider(target).notifier)
        .sessionGeneration;
    _opening = true;
    widget.onPromptChanged?.call(true);
    try {
      final link = await ref
          .read(managedConnectionsControllerProvider(target).notifier)
          .exportUser(record.id, user.id);
      if (!mounted || link == null || !_current(target, generation)) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      late final DialogRoute<void> route;
      route = DialogRoute<void>(
        context: context,
        builder: (_) => InboundUserExportDialog(
          link: link,
          name: user.name,
          available: () => _current(target, generation),
          onClose: () {
            if (route.isActive) navigator.removeRoute(route);
          },
        ),
      );
      _navigator = navigator;
      _editor = route;
      await navigator.push(route);
      if (identical(_editor, route)) _editor = null;
    } finally {
      _opening = false;
      if (mounted) widget.onPromptChanged?.call(false);
    }
  }

  Future<bool> _mutate(
    _ConnectionAction action, {
    required ServerConnectionTarget target,
    required int generation,
    required String name,
    String? typeId,
    ConnectionDraft? draft,
    ManagedXrayConnection? record,
  }) async {
    if (action == _ConnectionAction.delete && (_editor != null || _opening)) {
      return false;
    }
    if (_confirmation != null || !_current(target, generation)) return false;
    final forms = ref.read(connectionFormsProvider);
    final port = draft == null ? record!.port : forms[typeId]!.port(draft);
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<({String? value})>(
      context: context,
      builder: (context) => _MutationPrompt(
        server: widget.server,
        name: name,
        port: port,
        action: action,
      ),
    );
    _navigator = navigator;
    _confirmation = route;
    if (action == _ConnectionAction.delete) widget.onPromptChanged?.call(true);
    final confirmed = await navigator.push(route);
    final currentRoute = identical(_confirmation, route);
    if (currentRoute) _confirmation = null;
    if (mounted && action == _ConnectionAction.delete) {
      widget.onPromptChanged?.call(false);
    }
    if (!currentRoute || confirmed == null || !_current(target, generation)) {
      return false;
    }
    final controller = ref.read(
      managedConnectionsControllerProvider(target).notifier,
    );
    return await switch (action) {
      _ConnectionAction.create => controller.create(
        name,
        typeId!,
        draft!,
        sudoPassword: confirmed.value,
      ),
      _ConnectionAction.update => controller.update(
        record!.id,
        name,
        draft!,
        sudoPassword: confirmed.value,
      ),
      _ConnectionAction.delete => controller.delete(
        record!.id,
        sudoPassword: confirmed.value,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = Theme.of(context).extension<AppPalette>()!;
    final state = ref.watch(managedConnectionsControllerProvider(_target));
    final connection = ref.watch(serverConnectionControllerProvider(_target));
    ref.listen(serverConnectionControllerProvider(_target), (_, next) {
      if (!next.connected) cancelDialogs();
    });
    final xray = ref.watch(xrayControllerProvider(_target));
    final types = ref.watch(connectionTypesProvider);
    final forms = ref.watch(connectionFormsProvider);
    final userRecords = _userRecords(exporting: true);
    final editableUserRecords = _userRecords();
    final available =
        connection.connected &&
        xray.presence == XrayPresence.installed &&
        xray.version == supportedXrayVersion;
    final blocked =
        widget.blocked || state.busy || connection.busy || xray.busy;
    return Container(
      key: const Key('vpnConnectionsSection'),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.vpnConnections,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          if (state.stage case final stage?) ...[
            Semantics(
              liveRegion: true,
              child: Text(
                _progress(context, stage),
                key: const Key('connectionProgressMessage'),
              ),
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              key: const Key('connectionCreationProgress'),
              semanticsLabel: _progress(context, stage),
              color: palette.green,
              backgroundColor: palette.greenSurface,
            ),
            const SizedBox(height: 12),
          ],
          if (state.error case final error?) ...[
            Text(
              managedConnectionMessage(context, error),
              key: const Key('managedConnectionError'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            const SizedBox(height: 12),
          ],
          if (state.connectionError case final error?) ...[
            Text(serverConnectionMessage(context, error)),
            const SizedBox(height: 12),
          ],
          if (!connection.connected) ...[
            Text(l10n.connectionOffline),
            const SizedBox(height: 12),
          ],
          if (!available) ...[
            Text(l10n.connectionPrerequisite),
            const SizedBox(height: 12),
          ],
          if (state.records.isEmpty) Text(l10n.vpnConnectionsEmpty),
          for (final record in state.records) ...[
            Container(
              key: Key('connection-${record.id}'),
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: palette.border)),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final label =
                      types
                          .where((t) => t.id == record.typeId)
                          .firstOrNull
                          ?.label ??
                      l10n.connectionUnsupported;
                  final status =
                      record.status == ManagedConnectionStatus.unknown
                      ? ''
                      : ' · ${_status(context, record.status)}';
                  final details = '$label · ${record.port}$status';
                  final enabled =
                      !blocked && available && forms.containsKey(record.typeId);
                  final actions = Wrap(
                    spacing: 4,
                    children: [
                      IconButton(
                        key: Key('editConnection-${record.id}'),
                        tooltip: l10n.editVpnConnection,
                        onPressed: enabled
                            ? () => unawaited(_openEditor(record))
                            : null,
                        icon: const Icon(Icons.edit_outlined),
                      ),
                      IconButton(
                        key: Key('deleteConnection-${record.id}'),
                        tooltip: l10n.deleteVpnConnection,
                        onPressed: enabled
                            ? () => unawaited(
                                _mutate(
                                  _ConnectionAction.delete,
                                  target: _target,
                                  generation: ref
                                      .read(
                                        serverConnectionControllerProvider(
                                          _target,
                                        ).notifier,
                                      )
                                      .sessionGeneration,
                                  name: record.name,
                                  record: record,
                                ),
                              )
                            : null,
                        icon: const Icon(Icons.delete_outline_rounded),
                      ),
                    ],
                  );
                  return constraints.maxWidth < 600
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              record.name,
                              style: Theme.of(context).textTheme.titleSmall
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 6),
                            Text(details),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: actions,
                            ),
                          ],
                        )
                      : Row(
                          children: [
                            Expanded(
                              child: Text(
                                record.name,
                                style: Theme.of(context).textTheme.titleSmall
                                    ?.copyWith(fontWeight: FontWeight.w600),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(child: Text(details)),
                            const SizedBox(width: 8),
                            actions,
                          ],
                        );
                },
              ),
            ),
          ],
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              key: const Key('openConnectionCreateButton'),
              onPressed: blocked || !available ? null : openCreate,
              style: connectionActionStyle(context),
              icon: const Icon(Icons.add),
              label: Text(l10n.createVpnConnection),
            ),
          ),
          const SizedBox(height: 24),
          Text(
            l10n.inboundUsers,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          if (state.users.values.every((users) => users.isEmpty))
            Text(l10n.inboundUsersEmpty),
          for (final record in state.records.where(
            (record) => record.visible && record.serverId == widget.server.id,
          ))
            for (final user
                in state.users[record.id] ?? <ManagedConnectionUser>[])
              Padding(
                key: Key('inboundUser-${record.id}-${user.id}'),
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            user.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleSmall
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            record.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: palette.mutedText,
                                  fontWeight: FontWeight.w500,
                                ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          key: Key('exportInboundUser-${record.id}-${user.id}'),
                          tooltip: l10n.exportInboundUser,
                          onPressed:
                              !blocked &&
                                  available &&
                                  userRecords.any((r) => r.id == record.id)
                              ? () => unawaited(_exportUser(record, user))
                              : null,
                          icon: const Icon(Icons.ios_share_rounded),
                        ),
                        IconButton(
                          key: Key('deleteInboundUser-${record.id}-${user.id}'),
                          tooltip: l10n.deleteInboundUser,
                          onPressed:
                              !blocked &&
                                  available &&
                                  editableUserRecords.any(
                                    (r) => r.id == record.id,
                                  )
                              ? () => unawaited(
                                  _mutateUser(
                                    _target,
                                    ref
                                        .read(
                                          serverConnectionControllerProvider(
                                            _target,
                                          ).notifier,
                                        )
                                        .sessionGeneration,
                                    record.id,
                                    user.name,
                                    userId: user.id,
                                  ),
                                )
                              : null,
                          icon: const Icon(Icons.delete_outline_rounded),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              key: const Key('openInboundUserCreateButton'),
              onPressed: !blocked && available && editableUserRecords.isNotEmpty
                  ? () => unawaited(_openUserEditor())
                  : null,
              style: connectionActionStyle(context),
              icon: const Icon(Icons.person_add_outlined),
              label: Text(l10n.addInboundUser),
            ),
          ),
        ],
      ),
    );
  }
}

class _MutationPrompt extends StatefulWidget {
  const new({
    required this.server,
    required this.name,
    required this.port,
    required this.action,
  });
  final Server server;
  final String name;
  final int port;
  final _ConnectionAction action;
  @override
  State<_MutationPrompt> createState() => _MutationPromptState();
}

class _MutationPromptState extends State<_MutationPrompt> {
  bool _submitted = false;
  final _password = TextEditingController();
  @override
  void dispose() {
    _password
      ..clear()
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = Theme.of(context).extension<AppPalette>()!;
    final deleting = widget.action == _ConnectionAction.delete;
    final updating = widget.action == _ConnectionAction.update;
    final action = deleting
        ? 'Delete'
        : updating
        ? 'Update'
        : 'Create';
    final label = deleting
        ? l10n.deleteVpnConnection
        : updating
        ? l10n.saveVpnConnection
        : l10n.createVpnConnection;
    return AlertDialog(
      key: Key('connection${action}Confirmation'),
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.border),
      ),
      title: Text(
        deleting
            ? l10n.connectionDeleteConfirm
            : updating
            ? l10n.connectionUpdateConfirm
            : l10n.connectionCreateConfirm,
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${widget.server.name} · ${widget.name} · ${widget.port}'),
            if (deleting) ...[
              const SizedBox(height: 12),
              Text(l10n.connectionDeleteDescription),
            ],
            const SizedBox(height: 12),
            Text(l10n.connectionRestartWarning),
            const SizedBox(height: 12),
            Text(
              widget.server.authMethod == ServerAuthMethod.password
                  ? l10n.sudoSavedPasswordDescription
                  : l10n.sudoKeyPasswordDescription,
            ),
            const SizedBox(height: 12),
            ConnectionFormField(
              label: l10n.sudoPasswordOptional,
              fieldKey: const Key('connectionSudoPasswordField'),
              controller: _password,
              secret: true,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: Key('cancelConnection$action'),
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: Key('confirmConnection$action'),
          style: connectionActionStyle(context),
          onPressed: () {
            if (_submitted) return;
            _submitted = true;
            final value = _password.text.isEmpty ? null : _password.text;
            _password.clear();
            Navigator.pop(context, (value: value));
          },
          child: Text(label),
        ),
      ],
    );
  }
}
