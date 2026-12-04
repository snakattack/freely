import 'package:flutter/material.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/features/servers/presentation/server_widgets.dart';

class ConnectionFormField extends StatelessWidget {
  const new({
    required this.label,
    required this.fieldKey,
    required this.controller,
    this.hint,
    this.keyboardType,
    this.onChanged,
    this.secret = false,
    super.key,
  });
  final String label;
  final Key fieldKey;
  final TextEditingController controller;
  final String? hint;
  final TextInputType? keyboardType;
  final ValueChanged<String>? onChanged;
  final bool secret;

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<AppPalette>()!;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: palette.border),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.titleSmall
              ?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        TextField(
          key: fieldKey,
          controller: controller,
          keyboardType: keyboardType,
          onChanged: onChanged,
          obscureText: secret,
          autocorrect: false,
          enableSuggestions: false,
          smartDashesType: SmartDashesType.disabled,
          smartQuotesType: SmartQuotesType.disabled,
          decoration: InputDecoration(
            hintText: hint,
            filled: true,
            fillColor: palette.surface,
            border: border,
            enabledBorder: border,
            focusedBorder: border.copyWith(
              borderSide: BorderSide(color: palette.green, width: 1.5),
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 14,
            ),
          ),
        ),
      ],
    );
  }
}

ButtonStyle connectionActionStyle(BuildContext context) =>
    FilledButton.styleFrom(
      backgroundColor: serverActionColor(context),
      foregroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
    );
