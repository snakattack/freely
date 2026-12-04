import 'package:flutter/material.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/features/servers/domain/server_model.dart';

Color serverActionColor(BuildContext context) {
  final palette = Theme.of(context).extension<AppPalette>()!;
  final shade = Theme.of(context).brightness == Brightness.dark ? 0.36 : 0.12;
  return Color.alphaBlend(Colors.black.withValues(alpha: shade), palette.green);
}

class ServerCard extends StatelessWidget {
  const new({required this.server, required this.onTap, super.key});

  final Server server;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<AppPalette>()!;
    final address = server.ip.contains(':')
        ? '[${server.ip}]:${server.port}'
        : '${server.ip}:${server.port}';
    final authMethod = server.authMethod == ServerAuthMethod.password
        ? context.l10n.password
        : context.l10n.sshKey;
    return Material(
      key: Key('serverCard-${server.id}'),
      color: palette.surface,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: palette.border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                server.name,
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Text(address, style: TextStyle(color: palette.mutedText)),
              const SizedBox(height: 4),
              Text(
                context.l10n.serverUserAuth(server.user, authMethod),
                style: TextStyle(color: palette.mutedText),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
