import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/xray_connections/application/managed_connections_controller.dart';
import 'package:freely/features/xray_connections/domain/managed_connection.dart';
import 'package:freely/features/xray_connections/presentation/connection_form_field.dart';
import 'package:freely/features/xray_connections/presentation/managed_connections_section.dart';

class InboundUserEditorDialog extends ConsumerStatefulWidget {
  const new({
    required this.server,
    required this.records,
    required this.onClose,
    required this.onSubmit,
    required this.available,
    super.key,
  });
  final Server server;
  final List<ManagedXrayConnection> records;
  final VoidCallback onClose;
  final Future<bool> Function(String, String) onSubmit;
  final bool Function() available;
  @override
  ConsumerState<InboundUserEditorDialog> createState() =>
      _InboundUserEditorDialogState();
}

class _InboundUserEditorDialogState
    extends ConsumerState<InboundUserEditorDialog> {
  final _name = TextEditingController();
  String? _connectionId;
  bool _invalid = false;
  bool _submitting = false;
  bool _attempted = false;
  @override
  void initState() {
    super.initState();
    _connectionId = widget.records.firstOrNull?.id;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting || !widget.available() || _connectionId == null) return;
    final name = _name.text.trim();
    if (name.isEmpty ||
        name.length > 120 ||
        RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch(_name.text)) {
      setState(() => _invalid = true);
      return;
    }
    setState(() {
      _invalid = false;
      _submitting = true;
      _attempted = true;
    });
    final success = await widget.onSubmit(_connectionId!, name);
    if (!mounted) return;
    setState(() => _submitting = false);
    if (success) widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = Theme.of(context).extension<AppPalette>()!;
    final state = ref.watch(
      managedConnectionsControllerProvider((
        serverId: widget.server.id,
        updatedAt: widget.server.updatedAt,
      )),
    );
    final blocked = _submitting || !widget.available();
    return Dialog(
      key: const Key('inboundUserEditorDialog'),
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.addInboundUser,
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                    ),
                    IconButton(
                      key: const Key('closeInboundUserEditor'),
                      onPressed: widget.onClose,
                      tooltip: l10n.cancel,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  widget.server.name,
                  style: TextStyle(color: palette.mutedText),
                ),
                const SizedBox(height: 24),
                IgnorePointer(
                  ignoring: blocked,
                  child: ConnectionFormField(
                    label: l10n.inboundUserName,
                    fieldKey: const Key('inboundUserNameField'),
                    controller: _name,
                    onChanged: (_) => setState(() => _invalid = false),
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  l10n.inboundUserConnection,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  key: const Key('inboundUserConnectionField'),
                  initialValue: _connectionId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 14,
                    ),
                  ),
                  items: [
                    for (final record in widget.records)
                      DropdownMenuItem(
                        value: record.id,
                        child: Text(
                          '${record.name} · ${record.port}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: blocked
                      ? null
                      : (value) => setState(() => _connectionId = value),
                ),
                const SizedBox(height: 20),
                Text(l10n.connectionRestartWarning),
                if (_invalid || _attempted && state.error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _invalid
                        ? l10n.inboundUserInvalidName
                        : managedConnectionMessage(context, state.error!),
                    key: const Key('inboundUserInputError'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
                if (state.busy) ...[
                  const SizedBox(height: 12),
                  LinearProgressIndicator(color: palette.green),
                ],
                const SizedBox(height: 24),
                FilledButton(
                  key: const Key('createInboundUserButton'),
                  onPressed: blocked ? null : () => unawaited(_submit()),
                  style: connectionActionStyle(context),
                  child: Text(l10n.addInboundUser),
                ),
                TextButton(onPressed: widget.onClose, child: Text(l10n.cancel)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class InboundUserMutationPrompt extends StatefulWidget {
  const new({
    required this.server,
    required this.connection,
    required this.name,
    required this.deleting,
    super.key,
  });
  final Server server;
  final ManagedXrayConnection connection;
  final String name;
  final bool deleting;
  @override
  State<InboundUserMutationPrompt> createState() =>
      _InboundUserMutationPromptState();
}

class _InboundUserMutationPromptState extends State<InboundUserMutationPrompt> {
  final _password = TextEditingController();
  bool _submitted = false;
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
    return AlertDialog(
      key: Key(
        widget.deleting
            ? 'inboundUserDeleteConfirmation'
            : 'inboundUserCreateConfirmation',
      ),
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.border),
      ),
      title: Text(
        widget.deleting
            ? l10n.inboundUserDeleteConfirm
            : l10n.inboundUserCreateConfirm,
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${widget.server.name} · ${widget.connection.name} · '
              '${widget.name}',
            ),
            if (widget.deleting) ...[
              const SizedBox(height: 12),
              Text(l10n.inboundUserDeleteDescription),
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
              fieldKey: const Key('inboundUserSudoPasswordField'),
              controller: _password,
              secret: true,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('cancelInboundUserMutation'),
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const Key('confirmInboundUserMutation'),
          style: connectionActionStyle(context),
          onPressed: () {
            if (_submitted) return;
            _submitted = true;
            final value = _password.text.isEmpty ? null : _password.text;
            _password.clear();
            Navigator.pop(context, (value: value));
          },
          child: Text(
            widget.deleting ? l10n.deleteInboundUser : l10n.addInboundUser,
          ),
        ),
      ],
    );
  }
}

class InboundUserExportDialog extends StatefulWidget {
  const new({
    required this.link,
    required this.name,
    required this.onClose,
    required this.available,
    super.key,
  });
  final String link;
  final String name;
  final VoidCallback onClose;
  final bool Function() available;
  @override
  State<InboundUserExportDialog> createState() =>
      _InboundUserExportDialogState();
}

class _InboundUserExportDialogState extends State<InboundUserExportDialog> {
  bool _copied = false;
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = Theme.of(context).extension<AppPalette>()!;
    return AlertDialog(
      key: const Key('inboundUserExportDialog'),
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.border),
      ),
      title: Text('${l10n.exportInboundUser} · ${widget.name}'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l10n.inboundUserExportNotice),
              const SizedBox(height: 16),
              SelectableText(
                widget.link,
                key: const Key('inboundUserExportLink'),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: widget.onClose, child: Text(l10n.cancel)),
        FilledButton(
          key: const Key('copyInboundUserLink'),
          style: connectionActionStyle(context),
          onPressed: () async {
            if (!widget.available()) return;
            await Clipboard.setData(ClipboardData(text: widget.link));
            if (mounted) setState(() => _copied = true);
          },
          child: Text(
            _copied ? l10n.inboundUserLinkCopied : l10n.copyInboundUserLink,
          ),
        ),
      ],
    );
  }
}
