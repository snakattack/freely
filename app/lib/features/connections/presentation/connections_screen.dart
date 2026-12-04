import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/core/widgets/empty_state.dart';
import 'package:freely/features/connections/application/client_connections_controller.dart';
import 'package:freely/features/connections/domain/client_connection_runtime.dart';
import 'package:freely/features/connections/domain/connection_profile.dart';
import 'package:freely/features/connections/presentation/client_connection_messages.dart';
import 'package:freely/features/connections/presentation/connection_import_dialog.dart';

class ConnectionsScreen extends ConsumerStatefulWidget {
  const new({super.key});
  @override
  ConsumerState<ConnectionsScreen> createState() => _ConnectionsScreenState();
}

class _ConnectionsScreenState extends ConsumerState<ConnectionsScreen>
    with WidgetsBindingObserver {
  DialogRoute<void>? _importRoute;
  NavigatorState? _navigator;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _closeImport();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive &&
        defaultTargetPlatform == TargetPlatform.windows) {
      return;
    }
    if (state != AppLifecycleState.resumed) _closeImport();
  }

  void _closeImport() {
    final route = _importRoute;
    final navigator = _navigator;
    _importRoute = null;
    if (route == null || navigator == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (navigator.mounted && route.isActive) navigator.removeRoute(route);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _openImport() async {
    if (_importRoute != null) return;
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
      context: context,
      builder: (_) => ConnectionImportDialog(onClose: _closeImport),
    );
    _navigator = navigator;
    _importRoute = route;
    await navigator.push(route);
    if (identical(_importRoute, route)) _importRoute = null;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = Theme.of(context).extension<AppPalette>()!;
    final state = ref.watch(clientConnectionsControllerProvider);
    final controller = ref.read(clientConnectionsControllerProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.connections,
          key: const Key('sectionHeading'),
          style: Theme.of(context).textTheme.headlineSmall
              ?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 20),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            key: const Key('openClientImport'),
            onPressed: state.importing ? null : () => unawaited(_openImport()),
            icon: const Icon(Icons.add_link_rounded),
            label: Text(l10n.clientImport),
          ),
        ),
        const SizedBox(height: 24),
        Text(
          l10n.clientConnectionMode,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: palette.surface,
            border: Border.all(color: palette.border),
            borderRadius: BorderRadius.circular(8),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<ClientConnectionMode>(
              key: const Key('clientConnectionMode'),
              value: state.mode,
              isExpanded: true,
              onChanged:
                  state.busy ||
                      state.status == ClientConnectionStatus.connected ||
                      state.recoveryRequired
                  ? null
                  : (mode) {
                      if (mode != null) controller.selectMode(mode);
                    },
              items: [
                DropdownMenuItem(
                  value: ClientConnectionMode.systemProxy,
                  child: Text(l10n.clientSystemProxy),
                ),
                DropdownMenuItem(
                  value: ClientConnectionMode.tun,
                  child: Text(l10n.clientTun),
                ),
              ],
            ),
          ),
        ),
        if (state.mode == ClientConnectionMode.systemProxy) ...[
          const SizedBox(height: 12),
          Text(
            l10n.clientProxyCoverage,
            key: const Key('clientProxyCoverage'),
            style: TextStyle(color: palette.mutedText),
          ),
        ],
        if (state.error case final error?) ...[
          const SizedBox(height: 16),
          Semantics(
            liveRegion: true,
            child: Text(
              clientConnectionMessage(context, error),
              key: const Key('clientConnectionError'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        ],
        if (state.recoveryRequired) ...[
          const SizedBox(height: 12),
          Text(
            l10n.clientRecoveryRequired,
            key: const Key('clientRecoveryRequired'),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('recoverClientSession'),
              onPressed: state.busy
                  ? null
                  : () => unawaited(controller.recover()),
              icon: const Icon(Icons.restore_rounded),
              label: Text(l10n.clientRecover),
            ),
          ),
        ],
        if (state.profileError case final error?) ...[
          const SizedBox(height: 16),
          Text(
            clientProfileMessage(context, error),
            key: const Key('clientProfileError'),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: state.loading
                  ? null
                  : () => unawaited(controller.refresh()),
              child: Text(l10n.retry),
            ),
          ),
        ],
        const SizedBox(height: 24),
        if (state.loading)
          LinearProgressIndicator(color: palette.green)
        else if (state.profiles.isEmpty && state.profileError == null)
          EmptyState(
            icon: Icons.link_rounded,
            title: l10n.connectionsEmptyTitle,
            description: l10n.connectionsEmptyDescription,
          )
        else
          for (final profile in state.profiles) ...[
            _ProfileRow(
              profile: profile,
              state: state,
              onConnect: () => unawaited(controller.connect(profile.id)),
              onDisconnect: () => unawaited(controller.disconnect()),
            ),
            const SizedBox(height: 8),
          ],
      ],
    );
  }
}

class _ProfileRow extends StatelessWidget {
  const new({
    required this.profile,
    required this.state,
    required this.onConnect,
    required this.onDisconnect,
  });
  final ConnectionProfileSummary profile;
  final ClientConnectionsState state;
  final VoidCallback onConnect;
  final VoidCallback onDisconnect;
  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<AppPalette>()!;
    final l10n = context.l10n;
    final selected = state.profileId == profile.id;
    final status = selected
        ? state.status
        : ClientConnectionStatus.disconnected;
    final statusLabel = clientStatusMessage(context, status);
    final host = profile.address.contains(':')
        ? '[${profile.address}]'
        : profile.address;
    final address = '$host:${profile.port}';
    final active =
        selected &&
        (state.status == ClientConnectionStatus.connecting ||
            state.status == ClientConnectionStatus.connected);
    final canConnect =
        !state.busy &&
        !state.recoveryRequired &&
        state.status != ClientConnectionStatus.connected;
    return Container(
      key: Key('clientProfile-${profile.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(10),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 600;
          Widget field(String value, int flex, String key) => Expanded(
            flex: flex,
            child: Tooltip(
              message: value,
              child: Text(
                value,
                key: Key(key),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          );
          return Semantics(
            label:
                '${profile.typeLabel}, $address, ${profile.name}, $statusLabel',
            child: Row(
              children: [
                field(profile.typeLabel, 3, 'clientType-${profile.id}'),
                const SizedBox(width: 8),
                field(address, 4, 'clientAddress-${profile.id}'),
                const SizedBox(width: 8),
                field(profile.name, 4, 'clientName-${profile.id}'),
                const SizedBox(width: 8),
                Tooltip(
                  message: statusLabel,
                  child: narrow
                      ? Icon(
                          switch (status) {
                            ClientConnectionStatus.connected =>
                              Icons.check_circle_outline_rounded,
                            ClientConnectionStatus.connecting ||
                            ClientConnectionStatus.disconnecting =>
                              Icons.hourglass_top_rounded,
                            ClientConnectionStatus.failed =>
                              Icons.error_outline_rounded,
                            ClientConnectionStatus.disconnected =>
                              Icons.link_off_rounded,
                          },
                          key: Key('clientStatus-${profile.id}'),
                          size: 18,
                          color: status == ClientConnectionStatus.connected
                              ? palette.green
                              : palette.mutedText,
                        )
                      : Text(
                          statusLabel,
                          key: Key('clientStatus-${profile.id}'),
                        ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  key: Key(
                    active
                        ? 'disconnectClient-${profile.id}'
                        : 'connectClient-${profile.id}',
                  ),
                  tooltip: active ? l10n.disconnectServer : l10n.connectServer,
                  onPressed: active
                      ? onDisconnect
                      : canConnect
                      ? onConnect
                      : null,
                  icon: Icon(
                    active
                        ? Icons.stop_circle_outlined
                        : Icons.power_settings_new_rounded,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
