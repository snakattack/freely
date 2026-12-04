import 'package:flutter/material.dart';
import 'package:freely/core/localization/localization.dart';

enum AppSection {
  home(Icons.home_rounded, Icons.home_outlined),
  connections(Icons.link_rounded, Icons.link_outlined),
  servers(Icons.dns_rounded, Icons.dns_outlined);

  new(this.selectedIcon, this.icon);
  final IconData selectedIcon;
  final IconData icon;

  String label(BuildContext context) => switch (this) {
    home => context.l10n.home,
    connections => context.l10n.connections,
    servers => context.l10n.servers,
  };
}
