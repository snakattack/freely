import 'package:flutter/material.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/core/theme/app_theme.dart';

class HomeScreen extends StatelessWidget {
  const new({required this.onConnections, required this.onServers, super.key});

  final VoidCallback onConnections;
  final VoidCallback onServers;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final cards = [
        _DestinationCard(
          icon: Icons.link_rounded,
          title: context.l10n.connections,
          description: context.l10n.connectionsCardDescription,
          accent: _DestinationAccent.green,
          onTap: onConnections,
        ),
        _DestinationCard(
          icon: Icons.dns_rounded,
          title: context.l10n.servers,
          description: context.l10n.serversCardDescription,
          accent: _DestinationAccent.blue,
          onTap: onServers,
        ),
      ];
      return Column(
        key: const Key('homeContent'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _WelcomeHero(),
          const SizedBox(height: 32),
          if (constraints.maxWidth >= 760)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: cards[0]),
                const SizedBox(width: 24),
                Expanded(child: cards[1]),
              ],
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [cards[0], const SizedBox(height: 16), cards[1]],
            ),
          const SizedBox(height: 20),
          const _InfoBanner(),
        ],
      );
    },
  );
}

class _WelcomeHero extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<AppPalette>()!;
    final textTheme = Theme.of(context).textTheme;
    return Column(
      children: [
        Container(
          width: 132,
          height: 132,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: palette.greenSurface,
            border: Border.all(color: palette.greenBorder),
          ),
          child: Icon(Icons.shield_rounded, color: palette.green, size: 72),
        ),
        const SizedBox(height: 24),
        Text(
          context.l10n.welcomeTitle,
          textAlign: TextAlign.center,
          style: textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          context.l10n.welcomeDescription,
          textAlign: TextAlign.center,
          style: textTheme.titleMedium?.copyWith(color: palette.mutedText),
        ),
      ],
    );
  }
}

enum _DestinationAccent { green, blue }

class _DestinationCard extends StatelessWidget {
  const new({
    required this.icon,
    required this.title,
    required this.description,
    required this.accent,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String description;
  final _DestinationAccent accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<AppPalette>()!;
    final green = accent == _DestinationAccent.green;
    final accentColor = green ? palette.green : palette.blue;
    final surfaceColor = green ? palette.greenSurface : palette.blueSurface;
    final borderColor = green ? palette.greenBorder : palette.blueBorder;
    return Material(
      color: surfaceColor,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: borderColor),
        borderRadius: BorderRadius.circular(18),
      ),
      child: InkWell(
        key: Key(green ? 'connectionsCard' : 'serversCard'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Row(
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.08),
                  border: Border.all(color: borderColor),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: accentColor, size: 32),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      description,
                      style: Theme.of(context).textTheme.bodyMedium
                          ?.copyWith(color: palette.mutedText),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.arrow_forward_ios_rounded,
                color: accentColor,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InfoBanner extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<AppPalette>()!;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: palette.raised,
        border: Border.all(color: palette.greenBorder),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline_rounded, color: palette.green),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              context.l10n.valueDescription,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }
}
