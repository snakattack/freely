import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/app/shell/app_header.dart';
import 'package:freely/app/shell/app_navigation.dart';
import 'package:freely/app/shell/app_section.dart';
import 'package:freely/app/shell/app_section_controller.dart';
import 'package:freely/core/theme/theme_controller.dart';
import 'package:freely/features/connections/presentation/connections_screen.dart';
import 'package:freely/features/home/presentation/home_screen.dart';
import 'package:freely/features/servers/presentation/servers_screen.dart';

class AppShell extends ConsumerStatefulWidget {
  const new({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  final ScrollController _contentScrollController = ScrollController();

  void _select(AppSection section) {
    if (section == ref.read(appSectionProvider)) return;
    if (_contentScrollController.hasClients) {
      _contentScrollController.jumpTo(0);
    }
    ref.read(appSectionProvider.notifier).section = section;
  }

  @override
  void dispose() {
    _contentScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final section = ref.watch(appSectionProvider);
    return LayoutBuilder(
      builder: (context, constraints) {
        final mobile = constraints.maxWidth < 600;
        final desktop = constraints.maxWidth >= 1024;
        return Scaffold(
          body: SafeArea(
            child: Row(
              children: [
                if (desktop)
                  AppSidebar(section: section, onSelect: _select)
                else if (!mobile)
                  AppRail(section: section, onSelect: _select),
                Expanded(
                  child: Column(
                    children: [
                      AppHeader(
                        onThemeChanged: (mode) =>
                            ref.read(themeModeProvider.notifier).mode = mode,
                      ),
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, bodyConstraints) =>
                              SingleChildScrollView(
                                controller: _contentScrollController,
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minHeight: bodyConstraints.maxHeight,
                                  ),
                                  child: Align(
                                    alignment: section == AppSection.home
                                        ? Alignment.center
                                        : Alignment.topCenter,
                                    child: SizedBox(
                                      width: bodyConstraints.maxWidth,
                                      child: Padding(
                                        padding: EdgeInsets.fromLTRB(
                                          section == AppSection.home
                                              ? (mobile ? 20 : 40)
                                              : 24,
                                          mobile ? 28 : 42,
                                          section == AppSection.home
                                              ? (mobile ? 20 : 40)
                                              : 24,
                                          40,
                                        ),
                                        child: switch (section) {
                                          AppSection.home => HomeScreen(
                                            onConnections: () =>
                                                _select(AppSection.connections),
                                            onServers: () =>
                                                _select(AppSection.servers),
                                          ),
                                          AppSection.connections =>
                                            const ConnectionsScreen(),
                                          AppSection.servers =>
                                            const ServersScreen(),
                                        },
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          bottomNavigationBar: mobile
              ? NavigationBar(
                  selectedIndex: section.index,
                  onDestinationSelected: (index) =>
                      _select(AppSection.values[index]),
                  destinations: [
                    for (final section in AppSection.values)
                      NavigationDestination(
                        icon: Icon(section.icon),
                        selectedIcon: Icon(section.selectedIcon),
                        label: section.label(context),
                      ),
                  ],
                )
              : null,
        );
      },
    );
  }
}
