import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/features/connections/application/client_connections_controller.dart';
import 'package:freely/features/connections/presentation/client_connection_messages.dart';

class ConnectionImportDialog extends ConsumerStatefulWidget {
  const new({required this.onClose, super.key});
  final VoidCallback onClose;
  @override
  ConsumerState<ConnectionImportDialog> createState() =>
      _ConnectionImportDialogState();
}

class _ConnectionImportDialogState
    extends ConsumerState<ConnectionImportDialog> {
  final _uri = TextEditingController();
  bool _attempted = false;
  bool _submitting = false;
  @override
  void dispose() {
    _uri
      ..clear()
      ..dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() {
      _attempted = true;
      _submitting = true;
    });
    final success = await ref
        .read(clientConnectionsControllerProvider.notifier)
        .importUri(_uri.text);
    if (!mounted) return;
    setState(() => _submitting = false);
    if (success) {
      _uri.clear();
      widget.onClose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = Theme.of(context).extension<AppPalette>()!;
    final state = ref.watch(clientConnectionsControllerProvider);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: palette.border),
    );
    return Dialog(
      key: const Key('connectionImportDialog'),
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600),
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
                        l10n.clientImport,
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                    ),
                    IconButton(
                      onPressed: widget.onClose,
                      tooltip: l10n.cancel,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(l10n.clientImportDescription),
                const SizedBox(height: 24),
                Text(
                  l10n.clientImportLink,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const Key('clientImportUriField'),
                  controller: _uri,
                  enabled: !_submitting && !state.importing,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  smartDashesType: SmartDashesType.disabled,
                  smartQuotesType: SmartQuotesType.disabled,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: palette.surface,
                    border: border,
                    enabledBorder: border,
                    focusedBorder: border.copyWith(
                      borderSide: BorderSide(color: palette.green, width: 1.5),
                    ),
                  ),
                ),
                if (_attempted && state.profileError != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    clientProfileMessage(context, state.profileError!),
                    key: const Key('clientImportError'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
                if (state.importing) ...[
                  const SizedBox(height: 12),
                  LinearProgressIndicator(color: palette.green),
                ],
                const SizedBox(height: 24),
                FilledButton(
                  key: const Key('submitClientImport'),
                  onPressed: _submitting || state.importing
                      ? null
                      : () => unawaited(_submit()),
                  style: FilledButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.primary,
                    foregroundColor: Theme.of(context).colorScheme.onPrimary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    padding: const EdgeInsets.all(16),
                  ),
                  child: Text(l10n.clientImportSubmit),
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
