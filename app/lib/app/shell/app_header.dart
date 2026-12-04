import 'dart:async';

import 'package:flutter/material.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/features/settings/presentation/language_settings_dialog.dart';

class AppHeader extends StatelessWidget {
  const new({required this.onThemeChanged, super.key});

  final ValueChanged<ThemeMode> onThemeChanged;

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<AppPalette>()!;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      key: const Key('appHeader'),
      height: 68,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'FREELY',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
          ),
          IconButton(
            key: const Key('languageSettingsButton'),
            tooltip: context.l10n.languageSettings,
            onPressed: () => unawaited(
              showDialog<void>(
                context: context,
                builder: (context) => const LanguageSettingsDialog(),
              ),
            ),
            icon: const Icon(Icons.language_rounded),
          ),
          const SizedBox(width: 8),
          DecoratedBox(
            decoration: BoxDecoration(
              color: palette.raised,
              border: Border.all(color: palette.border),
              borderRadius: BorderRadius.circular(30),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _ThemeButton(
                  icon: Icons.light_mode_rounded,
                  tooltip: context.l10n.lightTheme,
                  selected: !dark,
                  onPressed: () => onThemeChanged(ThemeMode.light),
                ),
                _ThemeButton(
                  icon: Icons.dark_mode_rounded,
                  tooltip: context.l10n.darkTheme,
                  selected: dark,
                  onPressed: () => onThemeChanged(ThemeMode.dark),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ThemeButton extends StatelessWidget {
  const new({
    required this.icon,
    required this.tooltip,
    required this.selected,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<AppPalette>()!;
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon),
      style: IconButton.styleFrom(
        backgroundColor: selected ? palette.greenSurface : Colors.transparent,
        foregroundColor: selected ? palette.green : palette.mutedText,
        side: selected
            ? BorderSide(color: palette.greenBorder, width: 1.5)
            : BorderSide.none,
      ),
    );
  }
}
