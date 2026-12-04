import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/app/shell/app_section.dart';
import 'package:freely/app/shell/app_section_controller.dart';
import 'package:freely/app/shell/app_shell.dart';
import 'package:freely/core/localization/generated/app_localizations.dart';
import 'package:freely/core/localization/locale_resolution.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/core/theme/theme_controller.dart';
import 'package:freely/features/connections/application/client_connections_controller.dart';
import 'package:freely/features/settings/application/locale_controller.dart';

class FreelyApp extends ConsumerStatefulWidget {
  const new({super.key});

  @override
  ConsumerState<FreelyApp> createState() => _FreelyAppState();
}

class _FreelyAppState extends ConsumerState<FreelyApp>
    with WidgetsBindingObserver {
  late final ClientConnectionsController _connections;
  @override
  void initState() {
    super.initState();
    _connections = ref.read(clientConnectionsControllerProvider.notifier);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_connections.disconnect());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      unawaited(_connections.disconnect());
    }
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    final clean = await _connections.disconnect();
    if (!clean && mounted) {
      ref.read(appSectionProvider.notifier).section = AppSection.connections;
    }
    return clean ? AppExitResponse.exit : AppExitResponse.cancel;
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(clientConnectionsControllerProvider);
    return MaterialApp(
      title: 'Freely',
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: ref.watch(localePreferenceProvider).locale,
      localeListResolutionCallback: resolveAppLocale,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: ref.watch(themeModeProvider),
      debugShowCheckedModeBanner: false,
      home: const AppShell(),
    );
  }
}
