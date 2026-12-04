import 'package:flutter/material.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/presentation/server_connection_message.dart';

import 'package:freely/features/xray/application/xray_controller.dart';
import 'package:freely/features/xray/domain/xray_deployment.dart';
import 'package:freely/features/xray/presentation/xray_message.dart';

class ServerDetailScreen extends StatelessWidget {
  const new({
    required this.server,
    required this.onBack,
    required this.onEdit,
    required this.onDelete,
    this.onConnect,
    this.onDisconnect,
    this.onReboot,
    this.onInstallXray,
    this.onRemoveXray,
    this.onRefreshServerData,
    this.onCreateVpnConnection,
    this.refreshingServerData = false,
    this.managedConnectionsBusy = false,
    this.vpnConnections,
    this.xray = const XrayState(),
    this.connection = const ServerConnectionState(),
    this.busy = false,
    this.deleting = false,
    this.error,
    super.key,
  });

  final Server server;
  final VoidCallback onBack;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback? onConnect;
  final VoidCallback? onDisconnect;
  final VoidCallback? onReboot;
  final VoidCallback? onInstallXray;
  final VoidCallback? onRemoveXray;
  final VoidCallback? onRefreshServerData;
  final VoidCallback? onCreateVpnConnection;
  final bool refreshingServerData;
  final bool managedConnectionsBusy;
  final Widget? vpnConnections;
  final XrayState xray;
  final ServerConnectionState connection;
  final bool busy;
  final bool deleting;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = Theme.of(context).extension<AppPalette>()!;
    final phase = connection.phase;
    final connecting = phase == ServerConnectionPhase.connecting;
    final rebooting = phase == ServerConnectionPhase.rebooting;
    final status = switch (phase) {
      ServerConnectionPhase.connected => l10n.serverConnected,
      ServerConnectionPhase.connecting => l10n.connectingServer,
      ServerConnectionPhase.awaitingTrust => l10n.waitingHostKeyTrust,
      ServerConnectionPhase.awaitingPassphrase => l10n.waitingPassphrase,
      ServerConnectionPhase.rebooting => l10n.rebootInProgress,
      ServerConnectionPhase.failed => l10n.connectionFailed,
      ServerConnectionPhase.idle => l10n.serverDisconnected,
    };
    final operationBusy =
        busy ||
        connection.busy ||
        xray.busy ||
        refreshingServerData ||
        managedConnectionsBusy;
    final xrayStatus = switch (xray.operation) {
      XrayOperation.inspect => l10n.xrayInspecting,
      XrayOperation.install => l10n.xrayInstalling,
      XrayOperation.remove => l10n.xrayRemoving,
      null => switch (xray.presence) {
        XrayPresence.installed => l10n.xrayInstalled,
        XrayPresence.absent => l10n.xrayNotInstalled,
        XrayPresence.unknown => l10n.xrayUnknown,
      },
    };
    final message = xrayMessage(context, xray);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && !deleting) onBack();
      },
      child: Column(
        key: const Key('serverDetailScreen'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('allServersButton'),
              onPressed: deleting ? null : onBack,
              icon: const Icon(Icons.chevron_left_rounded),
              label: Text(l10n.allServers),
              style: TextButton.styleFrom(
                foregroundColor: palette.green,
                padding: EdgeInsets.zero,
              ),
            ),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: Text(
                  server.name,
                  key: const Key('serverDetailName'),
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ),
              PopupMenuButton<String>(
                key: const Key('serverActionsMenu'),
                enabled: !operationBusy,
                tooltip: l10n.serverMoreActions,
                onSelected: (action) =>
                    action == 'edit' ? onEdit() : onDelete(),
                itemBuilder: (context) => [
                  PopupMenuItem(value: 'edit', child: Text(l10n.editServer)),
                  PopupMenuItem(
                    value: 'delete',
                    child: Text(l10n.deleteServer),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            status,
            key: const Key('serverConnectionStatus'),
            style: TextStyle(
              color: connection.connected ? palette.green : palette.mutedText,
            ),
          ),
          if (connecting || rebooting) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(
              key: const Key('serverConnectionPreloader'),
              semanticsLabel: status,
              color: palette.green,
              backgroundColor: palette.greenSurface,
            ),
          ],
          if (connection.error != null) ...[
            const SizedBox(height: 12),
            Text(
              serverConnectionMessage(context, connection.error!),
              key: const Key('serverConnectionError'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          if (connection.rebootOutcome != null) ...[
            const SizedBox(height: 12),
            Text(
              connection.rebootOutcome == ServerRebootOutcome.accepted
                  ? l10n.rebootRequestAccepted
                  : l10n.rebootOutcomeUnknown,
              key: const Key('serverRebootOutcome'),
            ),
          ],
          if (deleting) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(semanticsLabel: l10n.serverDeleting),
          ],
          if (error != null) ...[
            const SizedBox(height: 12),
            Text(
              error!,
              key: const Key('serverDeleteError'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 24),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _Panel(
                  key: const Key('serverInformationCard'),
                  title: l10n.serverInformation,
                  icon: Icons.info_outline_rounded,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _InformationRow(
                        label: l10n.serverIp,
                        value: server.ip,
                        copy: true,
                      ),
                      _InformationRow(
                        label: l10n.serverPort,
                        value: '${server.port}',
                      ),
                      _InformationRow(
                        label: l10n.serverUser,
                        value: server.user,
                      ),
                      _InformationRow(
                        label: l10n.authMethod,
                        value: server.authMethod == ServerAuthMethod.password
                            ? l10n.password
                            : l10n.sshKey,
                      ),
                      _InformationRow(
                        key: const Key('serverOperatingSystemRow'),
                        label: l10n.serverOperatingSystem,
                        value: connection.operatingSystem ?? l10n.noData,
                      ),
                      _InformationRow(label: l10n.xrayCore, value: xrayStatus),
                      _InformationRow(
                        label: l10n.xrayVersion,
                        value: xray.version ?? l10n.noData,
                      ),
                      if (xray.busy)
                        LinearProgressIndicator(
                          key: const Key('xrayProgress'),
                          semanticsLabel: xrayStatus,
                          color: palette.green,
                          backgroundColor: palette.greenSurface,
                        ),
                      if (message != null)
                        Text(message, key: const Key('xrayMessage')),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: _Panel(
                  key: const Key('serverQuickActionsCard'),
                  title: l10n.quickActions,
                  icon: Icons.settings_outlined,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _ActionButton(
                        key: const Key('serverConnectionButton'),
                        title: rebooting
                            ? l10n.stopRebootWaiting
                            : connection.busy && !connection.connected
                            ? l10n.cancelConnection
                            : connection.connected
                            ? l10n.disconnectServer
                            : phase == ServerConnectionPhase.failed
                            ? l10n.retryConnection
                            : l10n.connectServer,
                        icon: connection.busy && !connection.connected
                            ? Icons.close_rounded
                            : connection.connected
                            ? Icons.link_off_rounded
                            : Icons.link_rounded,
                        onPressed: busy
                            ? null
                            : connection.busy || connection.connected
                            ? onDisconnect
                            : onConnect,
                      ),
                      const SizedBox(height: 10),
                      _ActionButton(
                        key: const Key('restartServerButton'),
                        title: l10n.restartServer,
                        icon: Icons.restart_alt_rounded,
                        onPressed: operationBusy || !connection.connected
                            ? null
                            : onReboot,
                      ),
                      const SizedBox(height: 10),
                      _ActionButton(
                        key: const Key('installXrayButton'),
                        title: xray.operation == XrayOperation.install
                            ? l10n.xrayInstalling
                            : l10n.installXray,
                        icon: Icons.download_rounded,
                        onPressed:
                            operationBusy ||
                                !connection.connected ||
                                xray.presence != XrayPresence.absent
                            ? null
                            : onInstallXray,
                      ),
                      if (xray.operation == XrayOperation.install) ...[
                        const SizedBox(height: 8),
                        LinearProgressIndicator(
                          key: const Key('xrayInstallActionProgress'),
                          semanticsLabel: l10n.xrayInstalling,
                          color: palette.green,
                          backgroundColor: palette.greenSurface,
                        ),
                      ],
                      const SizedBox(height: 10),
                      _ActionButton(
                        key: const Key('removeXrayButton'),
                        title: l10n.removeXray,
                        icon: Icons.delete_outline_rounded,
                        onPressed:
                            operationBusy ||
                                !connection.connected ||
                                xray.presence != XrayPresence.installed
                            ? null
                            : onRemoveXray,
                      ),
                      const SizedBox(height: 10),
                      _ActionButton(
                        key: const Key('refreshServerDataButton'),
                        title: refreshingServerData
                            ? l10n.refreshingServerData
                            : l10n.refreshServerData,
                        icon: Icons.refresh_rounded,
                        onPressed: operationBusy || !connection.connected
                            ? null
                            : onRefreshServerData,
                      ),
                      if (refreshingServerData) ...[
                        const SizedBox(height: 8),
                        LinearProgressIndicator(
                          key: const Key('serverDataRefreshProgress'),
                          semanticsLabel: l10n.refreshingServerData,
                          color: palette.green,
                          backgroundColor: palette.greenSurface,
                        ),
                      ],
                      const SizedBox(height: 10),
                      _ActionButton(
                        key: const Key('quickCreateVpnConnectionButton'),
                        title: l10n.createVpnConnection,
                        icon: Icons.add_rounded,
                        onPressed:
                            operationBusy ||
                                !connection.connected ||
                                xray.presence != XrayPresence.installed ||
                                xray.version != supportedXrayVersion
                            ? null
                            : onCreateVpnConnection,
                      ),
                      const SizedBox(height: 10),
                      _ActionButton(
                        key: const Key('editServerButton'),
                        title: l10n.editServer,
                        icon: Icons.edit_outlined,
                        onPressed: operationBusy ? null : onEdit,
                      ),
                      const SizedBox(height: 10),
                      _ActionButton(
                        key: const Key('deleteServerButton'),
                        title: l10n.deleteServer,
                        icon: Icons.delete_outline_rounded,
                        onPressed: operationBusy ? null : onDelete,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (vpnConnections case final section?) ...[
            const SizedBox(height: 18),
            section,
          ],
        ],
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const new({
    required this.title,
    required this.child,
    required this.icon,
    super.key,
  });
  final String title;
  final Widget child;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<AppPalette>()!;
    return LayoutBuilder(
      builder: (context, constraints) => Container(
        padding: EdgeInsets.all(constraints.maxWidth < 200 ? 10 : 18),
        decoration: BoxDecoration(
          color: palette.surface,
          border: Border.all(color: palette.border),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (constraints.maxWidth >= 200) ...[
                  Icon(icon, color: palette.green),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            child,
          ],
        ),
      ),
    );
  }
}

class _InformationRow extends StatelessWidget {
  const new({
    required this.label,
    required this.value,
    this.copy = false,
    super.key,
  });
  final String label;
  final String value;
  final bool copy;

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<AppPalette>()!;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: palette.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: TextStyle(color: palette.mutedText)),
          const SizedBox(height: 6),
          if (copy)
            Row(
              children: [
                Expanded(child: Text(value)),
                IconButton(
                  onPressed: null,
                  tooltip: context.l10n.copyServerIp,
                  icon: const Icon(Icons.copy_outlined),
                  iconSize: 18,
                ),
              ],
            )
          else
            Text(value),
        ],
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  const new({
    required this.title,
    required this.icon,
    this.onPressed,
    super.key,
  });
  final String title;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<AppPalette>()!;
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.all(10),
        backgroundColor: palette.raised,
        disabledBackgroundColor: palette.raised,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        disabledForegroundColor: palette.mutedText.withValues(alpha: 0.6),
        side: BorderSide(color: palette.border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => constraints.maxWidth < 150
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 20),
                  const SizedBox(height: 6),
                  Text(title, textAlign: TextAlign.center),
                ],
              )
            : Row(
                children: [
                  Icon(icon, size: 20),
                  const SizedBox(width: 10),
                  Expanded(child: Text(title)),
                ],
              ),
      ),
    );
  }
}
