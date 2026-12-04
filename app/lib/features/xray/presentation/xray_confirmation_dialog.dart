import 'package:flutter/material.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/features/servers/domain/server_model.dart';

class XrayConfirmationDialog extends StatefulWidget {
  const new({
    required this.server,
    required this.version,
    required this.removing,
    required this.onCancel,
    required this.onConfirm,
    super.key,
  });

  final Server server;
  final String version;
  final bool removing;
  final VoidCallback onCancel;
  final ValueChanged<String?> onConfirm;

  @override
  State<XrayConfirmationDialog> createState() => _XrayConfirmationDialogState();
}

class _XrayConfirmationDialogState extends State<XrayConfirmationDialog> {
  final _controller = TextEditingController();
  bool _submitted = false;

  void _submit() {
    if (_submitted) return;
    _submitted = true;
    final password = _controller.text.isEmpty ? null : _controller.text;
    _controller.clear();
    widget.onConfirm(password);
  }

  @override
  void dispose() {
    _controller
      ..clear()
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = Theme.of(context).extension<AppPalette>()!;
    return AlertDialog(
      key: const Key('xrayConfirmationDialog'),
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.border),
      ),
      title: Text(
        widget.removing ? l10n.confirmXrayRemove : l10n.confirmXrayInstall,
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.removing
                  ? l10n.xrayRemoveConfirmation(
                      widget.server.name,
                      widget.version,
                    )
                  : l10n.xrayInstallConfirmation(
                      widget.server.name,
                      widget.version,
                    ),
            ),
            const SizedBox(height: 12),
            Text(
              widget.server.authMethod == ServerAuthMethod.password
                  ? l10n.sudoSavedPasswordDescription
                  : l10n.sudoKeyPasswordDescription,
            ),
            const SizedBox(height: 16),
            TextField(
              key: const Key('xraySudoPasswordField'),
              controller: _controller,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              smartDashesType: SmartDashesType.disabled,
              smartQuotesType: SmartQuotesType.disabled,
              decoration: InputDecoration(labelText: l10n.sudoPasswordOptional),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('cancelXrayAction'),
          onPressed: () {
            _controller.clear();
            widget.onCancel();
          },
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const Key('confirmXrayAction'),
          onPressed: _submit,
          child: Text(widget.removing ? l10n.removeXray : l10n.installXray),
        ),
      ],
    );
  }
}
