import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/features/settings/application/locale_controller.dart';

class LanguageSettingsDialog extends ConsumerWidget {
  const new({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final palette = theme.extension<AppPalette>()!;
    final currentPreference = ref.watch(localePreferenceProvider);
    final actionShade = theme.brightness == Brightness.dark ? 0.36 : 0.12;
    final actionColor = Color.alphaBlend(
      Colors.black.withValues(alpha: actionShade),
      palette.green,
    );
    return AlertDialog(
      key: const Key('languageSettingsDialog'),
      scrollable: true,
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.border),
      ),
      title: Text(
        context.l10n.languageTitle,
        style: theme.textTheme.titleLarge?.copyWith(
          color: theme.colorScheme.onSurface,
          fontWeight: FontWeight.w700,
        ),
      ),
      content: RadioGroup<LocalePreference>(
        groupValue: currentPreference,
        onChanged: (value) {
          if (value != null) {
            ref.read(localePreferenceProvider.notifier).preference = value;
          }
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final preference in LocalePreference.values)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  color: preference == currentPreference
                      ? palette.greenSurface
                      : palette.raised,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                    side: BorderSide(
                      color: preference == currentPreference
                          ? palette.greenBorder
                          : palette.border,
                    ),
                  ),
                  child: RadioListTile<LocalePreference>(
                    key: Key('languageOption-${preference.name}'),
                    value: preference,
                    selected: preference == currentPreference,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                    fillColor: WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.selected)
                          ? palette.green
                          : palette.mutedText,
                    ),
                    title: Text(
                      switch (preference) {
                        LocalePreference.system => context.l10n.languageSystem,
                        LocalePreference.russian =>
                          context.l10n.languageRussian,
                        LocalePreference.english =>
                          context.l10n.languageEnglish,
                      },
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: theme.colorScheme.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          key: const Key('closeLanguageSettings'),
          onPressed: () => Navigator.of(context).pop(),
          style: FilledButton.styleFrom(
            backgroundColor: actionColor,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          child: Text(context.l10n.close),
        ),
      ],
    );
  }
}
