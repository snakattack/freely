import 'package:flutter/material.dart';
import 'package:freely/app/shell/app_section.dart';
import 'package:freely/core/theme/app_theme.dart';

class AppSidebar extends StatelessWidget {
  const new({required this.section, required this.onSelect, super.key});

  final AppSection section;
  final ValueChanged<AppSection> onSelect;

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<AppPalette>()!;
    return Container(
      key: const Key('desktopSidebar'),
      width: 260,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: palette.sidebar,
        border: Border(right: BorderSide(color: palette.border)),
      ),
      child: ListView(
        key: const Key('desktopNavigationScroll'),
        padding: EdgeInsets.zero,
        children: [
          for (final destination in AppSection.values)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Material(
                color: section == destination
                    ? palette.sidebarSelected
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  onTap: () => onSelect(destination),
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 18,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          section == destination
                              ? destination.selectedIcon
                              : destination.icon,
                          color: section == destination
                              ? palette.sidebarAccent
                              : palette.sidebarText,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            destination.label(context),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleSmall
                                ?.copyWith(color: palette.sidebarText),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class AppRail extends StatelessWidget {
  const new({required this.section, required this.onSelect, super.key});

  final AppSection section;
  final ValueChanged<AppSection> onSelect;

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<AppPalette>()!;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(right: BorderSide(color: palette.border)),
      ),
      child: NavigationRail(
        scrollable: true,
        backgroundColor: palette.sidebar,
        selectedIndex: section.index,
        onDestinationSelected: (index) => onSelect(AppSection.values[index]),
        labelType: NavigationRailLabelType.none,
        selectedIconTheme: IconThemeData(color: palette.sidebarAccent),
        unselectedIconTheme: IconThemeData(color: palette.sidebarText),
        indicatorColor: palette.sidebarSelected,
        leading: Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 32),
          child: Icon(Icons.shield_rounded, color: palette.sidebarAccent),
        ),
        destinations: [
          for (final destination in AppSection.values)
            NavigationRailDestination(
              icon: Tooltip(
                message: destination.label(context),
                child: Icon(destination.icon),
              ),
              selectedIcon: Icon(destination.selectedIcon),
              label: Text(destination.label(context)),
            ),
        ],
      ),
    );
  }
}
