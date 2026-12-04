import 'package:flutter/widgets.dart';
import 'package:freely/core/localization/generated/app_localizations.dart';

extension LocalizationContext on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);
}
