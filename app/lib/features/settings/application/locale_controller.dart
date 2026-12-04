import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum LocalePreference {
  system,
  russian,
  english;

  Locale? get locale => switch (this) {
    system => null,
    russian => const Locale('ru'),
    english => const Locale('en'),
  };
}

final localePreferenceProvider =
    NotifierProvider<LocaleController, LocalePreference>(LocaleController.new);

class LocaleController extends Notifier<LocalePreference> {
  @override
  LocalePreference build() => LocalePreference.system;

  LocalePreference get preference => state;

  set preference(LocalePreference preference) => state = preference;
}
