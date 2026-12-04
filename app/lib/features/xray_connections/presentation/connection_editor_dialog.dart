import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/features/servers/application/server_connection_controller.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/presentation/server_connection_message.dart';
import 'package:freely/features/xray/application/xray_controller.dart';
import 'package:freely/features/xray/domain/xray_deployment.dart';
import 'package:freely/features/xray_connections/application/managed_connections_controller.dart';
import 'package:freely/features/xray_connections/domain/managed_connection.dart';
import 'package:freely/features/xray_connections/presentation/connection_form.dart';
import 'package:freely/features/xray_connections/presentation/connection_form_field.dart';
import 'package:freely/features/xray_connections/presentation/managed_connections_section.dart';

class ConnectionEditorDialog extends ConsumerStatefulWidget {
  const new({
    required this.server,
    required this.onClose,
    required this.onSubmit,
    required this.blocked,
    this.initialName,
    this.initialTypeId,
    this.initialDraft,
    super.key,
  });
  final Server server;
  final VoidCallback onClose;
  final Future<bool> Function(String, String, ConnectionDraft) onSubmit;
  final bool Function() blocked;
  final String? initialName;
  final String? initialTypeId;
  final ConnectionDraft? initialDraft;

  @override
  ConsumerState<ConnectionEditorDialog> createState() =>
      _ConnectionEditorDialogState();
}

class _ConnectionEditorDialogState
    extends ConsumerState<ConnectionEditorDialog> {
  final _name = TextEditingController();
  String? _typeId;
  ConnectionDraft? _draft;
  ManagedConnectionError? _inputError;
  bool _submitting = false;
  bool _attempted = false;

  @override
  void initState() {
    super.initState();
    _name.text = widget.initialName ?? '';
    _typeId = widget.initialTypeId;
    _draft = widget.initialDraft;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final typeId = _typeId;
    final draft = _draft;
    if (typeId == null || draft == null || _submitting) return;
    final form = ref.read(connectionFormsProvider)[typeId];
    if (form == null) return;
    final port = form.port(draft);
    if (_name.text.trim().isEmpty || port < 1 || port > 65535) {
      setState(() {
        _inputError = _name.text.trim().isEmpty
            ? ManagedConnectionError.invalidName
            : ManagedConnectionError.invalidPort;
      });
      return;
    }
    setState(() {
      _inputError = null;
      _submitting = true;
      _attempted = true;
    });
    final success = await widget.onSubmit(_name.text, typeId, draft);
    if (!mounted) return;
    setState(() => _submitting = false);
    if (success) widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = Theme.of(context).extension<AppPalette>()!;
    final target = (
      serverId: widget.server.id,
      updatedAt: widget.server.updatedAt,
    );
    final managed = ref.watch(managedConnectionsControllerProvider(target));
    final connection = ref.watch(serverConnectionControllerProvider(target));
    final xray = ref.watch(xrayControllerProvider(target));
    final forms = ref.watch(connectionFormsProvider);
    final types = ref.watch(connectionTypesProvider);
    final available =
        connection.connected &&
        xray.presence == XrayPresence.installed &&
        xray.version == supportedXrayVersion;
    final blocked =
        widget.blocked() ||
        _submitting ||
        managed.busy ||
        connection.busy ||
        xray.busy ||
        !available;
    final typeId = _typeId;
    final form = forms[typeId];
    final editing = widget.initialTypeId != null;
    final error = _inputError ?? (_attempted ? managed.error : null);
    return Dialog(
      key: const Key('connectionEditorDialog'),
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        l10n.vpnConnections,
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ),
                    IconButton(
                      key: const Key('closeConnectionEditor'),
                      onPressed: widget.onClose,
                      tooltip: l10n.cancel,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  widget.server.name,
                  key: const Key('connectionFormServer'),
                  style: TextStyle(color: palette.mutedText),
                ),
                const SizedBox(height: 24),
                if (typeId == null) ...[
                  Text(l10n.chooseConnectionType),
                  const SizedBox(height: 16),
                  for (final descriptor in types) ...[
                    OutlinedButton(
                      key: Key('connectionType-${descriptor.id}'),
                      onPressed: blocked || forms[descriptor.id] == null
                          ? null
                          : () => setState(() {
                              _typeId = descriptor.id;
                              _draft = forms[descriptor.id]!.initialDraft;
                            }),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: palette.green,
                        side: BorderSide(color: palette.greenBorder),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        padding: const EdgeInsets.all(16),
                      ),
                      child: Text(descriptor.label),
                    ),
                    const SizedBox(height: 12),
                  ],
                ] else if (form != null) ...[
                  Text(
                    types
                            .where((type) => type.id == typeId)
                            .firstOrNull
                            ?.label ??
                        l10n.connectionUnsupported,
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 24),
                  IgnorePointer(
                    ignoring: blocked,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ConnectionFormField(
                          label: l10n.connectionName,
                          fieldKey: const Key('connectionNameField'),
                          controller: _name,
                          onChanged: (_) => setState(() => _inputError = null),
                        ),
                        const SizedBox(height: 20),
                        form.builder(
                          (draft) => setState(() {
                            _draft = draft;
                            _inputError = null;
                          }),
                          initialDraft:
                              widget.initialDraft ?? form.initialDraft,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text('${widget.server.name} · ${form.port(_draft!)}'),
                  const SizedBox(height: 12),
                  Text(l10n.connectionRestartWarning),
                  if (error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      managedConnectionMessage(context, error),
                      key: const Key('connectionInputError'),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                  if (_attempted && managed.connectionError != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      serverConnectionMessage(
                        context,
                        managed.connectionError!,
                      ),
                    ),
                  ],
                  if (managed.stage != null) ...[
                    const SizedBox(height: 12),
                    LinearProgressIndicator(
                      key: const Key('connectionFormProgress'),
                      color: palette.green,
                      backgroundColor: palette.greenSurface,
                    ),
                  ],
                  const SizedBox(height: 24),
                  FilledButton(
                    key: Key(
                      editing
                          ? 'saveManagedConnectionButton'
                          : 'createManagedConnectionButton',
                    ),
                    onPressed: blocked ? null : () => unawaited(_submit()),
                    style: connectionActionStyle(context),
                    child: Text(
                      editing
                          ? l10n.saveVpnConnection
                          : l10n.createVpnConnection,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                TextButton.icon(
                  key: const Key('connectionFormBack'),
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.arrow_back_rounded),
                  label: Text(l10n.connectionBack),
                  style: TextButton.styleFrom(
                    foregroundColor: palette.mutedText,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
