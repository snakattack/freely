import 'package:flutter/material.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/features/xray_connections/domain/managed_connection.dart';
import 'package:freely/features/xray_connections/presentation/connection_form.dart';
import 'package:freely/features/xray_connections/presentation/connection_form_field.dart';
import 'package:freely/features/xray_connections/protocols/vless_reality/vless_reality_handler.dart';

final vlessRealityFormRegistration = ConnectionFormRegistration(
  builder: (onChanged, {initialDraft}) => VlessRealityForm(
    onChanged: onChanged,
    initialDraft: initialDraft as VlessRealityDraft?,
  ),
  initialDraft: const VlessRealityDraft(),
  port: (draft) =>
      (draft as VlessRealityDraft).port ?? VlessRealityHandler.defaultPort,
);

class VlessRealityForm extends StatefulWidget {
  const new({required this.onChanged, this.initialDraft, super.key});
  final ValueChanged<ConnectionDraft> onChanged;
  final VlessRealityDraft? initialDraft;
  @override
  State<VlessRealityForm> createState() => _VlessRealityFormState();
}

class _VlessRealityFormState extends State<VlessRealityForm> {
  final _port = TextEditingController();
  final _target = TextEditingController();
  final _sni = TextEditingController();
  @override
  void initState() {
    super.initState();
    final draft = widget.initialDraft;
    _port.text = draft?.port?.toString() ?? '';
    _target.text = draft?.target ?? VlessRealityHandler.defaultTarget;
    _sni.text = draft?.serverName ?? VlessRealityHandler.defaultTarget;
  }

  void _changed(String _) => widget.onChanged(
    VlessRealityDraft(
      port: _port.text.trim().isEmpty
          ? null
          : int.tryParse(_port.text.trim()) ?? 0,
      target: _target.text.trim().isEmpty ? null : _target.text.trim(),
      serverName: _sni.text.trim().isEmpty ? null : _sni.text.trim(),
    ),
  );
  @override
  void dispose() {
    _port.dispose();
    _target.dispose();
    _sni.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConnectionFormField(
          label: l10n.connectionPort,
          fieldKey: const Key('connectionPortField'),
          controller: _port,
          keyboardType: TextInputType.number,
          onChanged: _changed,
          hint: '${VlessRealityHandler.defaultPort}',
        ),
        const SizedBox(height: 20),
        LayoutBuilder(
          builder: (context, constraints) {
            final target = ConnectionFormField(
              label: l10n.connectionTarget,
              fieldKey: const Key('connectionTargetField'),
              controller: _target,
              onChanged: _changed,
            );
            final sni = ConnectionFormField(
              label: l10n.connectionServerName,
              fieldKey: const Key('connectionSniField'),
              controller: _sni,
              onChanged: _changed,
            );
            return constraints.maxWidth < 460
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [target, const SizedBox(height: 20), sni],
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: target),
                      const SizedBox(width: 16),
                      Expanded(child: sni),
                    ],
                  );
          },
        ),
      ],
    );
  }
}
