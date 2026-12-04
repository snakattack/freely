import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/features/servers/application/server_connection_controller.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/presentation/server_connection_message.dart';
import 'package:freely/features/servers/presentation/server_detail_screen.dart';
import 'package:freely/features/xray/application/xray_controller.dart';
import 'package:freely/features/xray/domain/xray_deployment.dart';
import 'package:freely/features/xray/presentation/xray_confirmation_dialog.dart';
import 'package:freely/features/xray_connections/application/managed_connections_controller.dart';
import 'package:freely/features/xray_connections/presentation/managed_connections_section.dart';

typedef _RebootRequest = ({String? sudoPassword});

class ServerConnectionBoundary extends ConsumerStatefulWidget {
  const new({
    required this.server,
    required this.busy,
    required this.deleting,
    required this.error,
    required this.onBack,
    required this.onEdit,
    required this.onDelete,
    super.key,
  });
  final Server server;
  final bool busy;
  final bool deleting;
  final String? error;
  final VoidCallback onBack;
  final VoidCallback onEdit;
  final void Function(Future<void> Function()) onDelete;

  @override
  ConsumerState<ServerConnectionBoundary> createState() =>
      _ServerConnectionBoundaryState();
}

class _ServerConnectionBoundaryState
    extends ConsumerState<ServerConnectionBoundary>
    with WidgetsBindingObserver {
  DialogRoute<void>? _prompt;
  DialogRoute<_RebootRequest>? _rebootPrompt;
  DialogRoute<_RebootRequest>? _xrayPrompt;
  late final ServerConnectionTarget _entryTarget;
  NavigatorState? _navigator;
  ServerConnectionPhase? _promptPhase;
  bool _leaving = false;
  bool _autoAttempted = false;
  bool _refreshingServerData = false;
  bool _managedPromptBusy = false;
  final _managedSection = GlobalKey<ManagedConnectionsSectionState>();

  ServerConnectionTarget get _target =>
      (serverId: widget.server.id, updatedAt: widget.server.updatedAt);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _entryTarget = _target;
    WidgetsBinding.instance.addPostFrameCallback((_) => _tryAutoConnect());
  }

  void _tryAutoConnect() {
    if (!mounted || _leaving || _autoAttempted) return;
    if (_target != _entryTarget) {
      _autoAttempted = true;
      return;
    }
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
      _autoAttempted = true;
      return;
    }
    if (widget.busy) return;
    _autoAttempted = true;
    unawaited(
      ref.read(serverConnectionControllerProvider(_target).notifier).connect(),
    );
  }

  @override
  void didUpdateWidget(covariant ServerConnectionBoundary oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.server.updatedAt != widget.server.updatedAt ||
        oldWidget.server.id != widget.server.id) {
      _removePrompt();
      _removeRebootPrompt();
      _removeXrayPrompt();
      _managedSection.currentState?.cancelDialogs();
      _autoAttempted = true;
      final previous = ref.read(
        serverConnectionControllerProvider((
          serverId: oldWidget.server.id,
          updatedAt: oldWidget.server.updatedAt,
        )).notifier,
      );
      unawaited(Future<void>.microtask(previous.disconnect));
    } else if (oldWidget.busy && !widget.busy && !_autoAttempted) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _tryAutoConnect());
    }
  }

  void _removeRebootPrompt() {
    final route = _rebootPrompt;
    final navigator = _navigator;
    _rebootPrompt = null;
    if (route == null || navigator == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (navigator.mounted && route.isActive) navigator.removeRoute(route);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _removeXrayPrompt() {
    final route = _xrayPrompt;
    final navigator = _navigator;
    _xrayPrompt = null;
    if (route == null || navigator == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (navigator.mounted && route.isActive) navigator.removeRoute(route);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _confirmXray({required bool removing}) async {
    final target = _target;
    final provider = serverConnectionControllerProvider(target);
    final xrayProvider = xrayControllerProvider(target);
    final current = ref.read(xrayProvider);
    if (_managedPromptBusy ||
        _leaving ||
        _refreshingServerData ||
        widget.busy ||
        _xrayPrompt != null ||
        _rebootPrompt != null ||
        !ref.read(provider).connected ||
        ref.read(provider).busy ||
        current.busy ||
        ref.read(managedConnectionsControllerProvider(target)).busy) {
      return;
    }
    if (removing
        ? current.presence != XrayPresence.installed
        : current.presence != XrayPresence.absent) {
      return;
    }
    final version = removing ? current.version! : supportedXrayVersion;
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<_RebootRequest>(
      context: context,
      builder: (context) => XrayConfirmationDialog(
        server: widget.server,
        version: version,
        removing: removing,
        onCancel: navigator.pop,
        onConfirm: (password) => navigator.pop((sudoPassword: password)),
      ),
    );
    _navigator = navigator;
    setState(() => _xrayPrompt = route);
    final confirmed = await navigator.push(route);
    if (!mounted || !identical(_xrayPrompt, route)) return;
    setState(() => _xrayPrompt = null);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (confirmed == null ||
        _leaving ||
        widget.busy ||
        target != _target ||
        lifecycle != null && lifecycle != AppLifecycleState.resumed ||
        !ref.read(provider).connected ||
        ref.read(provider).busy) {
      return;
    }
    final controller = ref.read(xrayProvider.notifier);
    if (removing) {
      await controller.remove(
        expectedVersion: version,
        sudoPassword: confirmed.sudoPassword,
      );
    } else {
      await controller.install(sudoPassword: confirmed.sudoPassword);
    }
  }

  Future<void> _confirmReboot() async {
    final target = _target;
    final provider = serverConnectionControllerProvider(target);
    if (_managedPromptBusy ||
        _leaving ||
        _refreshingServerData ||
        widget.busy ||
        _rebootPrompt != null ||
        _xrayPrompt != null ||
        ref.read(provider).busy ||
        !ref.read(provider).connected ||
        ref.read(managedConnectionsControllerProvider(target)).busy) {
      return;
    }
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<_RebootRequest>(
      context: context,
      builder: (context) => _RebootPrompt(
        server: widget.server,
        onCancel: navigator.pop,
        onConfirm: (password) => navigator.pop((sudoPassword: password)),
      ),
    );
    _navigator = navigator;
    setState(() => _rebootPrompt = route);
    final confirmed = await navigator.push(route);
    if (!mounted || !identical(_rebootPrompt, route)) return;
    setState(() => _rebootPrompt = null);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (confirmed != null &&
        !_leaving &&
        !widget.busy &&
        !ref.read(provider).busy &&
        target == _target &&
        (lifecycle == null || lifecycle == AppLifecycleState.resumed) &&
        ref.read(provider).connected) {
      await ref
          .read(provider.notifier)
          .reboot(sudoPassword: confirmed.sudoPassword);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive &&
        defaultTargetPlatform == TargetPlatform.windows) {
      return;
    }
    if (state != AppLifecycleState.resumed) {
      _autoAttempted = true;
      unawaited(_disconnect());
    }
  }

  void _removePrompt() {
    final prompt = _prompt;
    final navigator = _navigator;
    _prompt = null;
    _promptPhase = null;
    if (prompt == null || navigator == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (navigator.mounted && prompt.isActive) navigator.removeRoute(prompt);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _disconnect() async {
    _removePrompt();
    _removeRebootPrompt();
    _removeXrayPrompt();
    _managedSection.currentState?.cancelDialogs();
    if (!mounted) return;
    await ref
        .read(serverConnectionControllerProvider(_target).notifier)
        .disconnect();
  }

  Future<void> _refreshServerData() async {
    final target = _target;
    final provider = serverConnectionControllerProvider(target);
    final xrayProvider = xrayControllerProvider(target);
    final connection = ref.read(provider);
    if (_managedPromptBusy ||
        _refreshingServerData ||
        _leaving ||
        widget.busy ||
        !connection.connected ||
        connection.busy ||
        ref.read(xrayProvider).busy ||
        ref.read(managedConnectionsControllerProvider(target)).busy ||
        _rebootPrompt != null ||
        _xrayPrompt != null) {
      return;
    }
    final controller = ref.read(provider.notifier);
    final generation = controller.sessionGeneration;
    setState(() => _refreshingServerData = true);
    try {
      await controller.refreshOperatingSystem();
      if (!mounted ||
          _leaving ||
          target != _target ||
          !ref.read(provider).connected ||
          generation != controller.sessionGeneration) {
        return;
      }
      await ref.read(xrayProvider.notifier).refresh();
      if (mounted &&
          !_leaving &&
          target == _target &&
          ref.read(provider).connected &&
          generation == controller.sessionGeneration) {
        await ref
            .read(managedConnectionsControllerProvider(target).notifier)
            .refresh();
      }
    } finally {
      if (mounted) setState(() => _refreshingServerData = false);
    }
  }

  Future<void> _leave(VoidCallback callback) async {
    if (_leaving) return;
    _leaving = true;
    await _disconnect();
    if (mounted) callback();
  }

  void _syncPrompt(ServerConnectionState state) {
    if (!mounted) return;
    final phase = state.phase;
    if (!state.connected) {
      _removeRebootPrompt();
      _removeXrayPrompt();
    }
    final needsPrompt =
        phase == ServerConnectionPhase.awaitingTrust ||
        phase == ServerConnectionPhase.awaitingPassphrase;
    if (!needsPrompt) {
      _removePrompt();
      return;
    }
    if (_prompt != null && _promptPhase == phase) return;
    _removePrompt();
    final navigator = Navigator.of(context, rootNavigator: true);
    final challenge = state.hostKeyChallenge;
    if (phase == ServerConnectionPhase.awaitingTrust && challenge == null) {
      return;
    }
    final route = DialogRoute<void>(
      context: context,
      builder: (context) => phase == ServerConnectionPhase.awaitingTrust
          ? _HostKeyPrompt(
              server: widget.server,
              keyValue: challenge!,
              previousKey: state.previousHostKey,
              onCancel: () => unawaited(_disconnect()),
              onTrust: () {
                _removePrompt();
                unawaited(
                  ref
                      .read(
                        serverConnectionControllerProvider(_target).notifier,
                      )
                      .trustHostKey(),
                );
              },
            )
          : _PassphrasePrompt(
              error: state.error,
              onCancel: () => unawaited(_disconnect()),
              onSubmit: (passphrase) {
                _removePrompt();
                unawaited(
                  ref
                      .read(
                        serverConnectionControllerProvider(_target).notifier,
                      )
                      .submitPassphrase(passphrase),
                );
              },
            ),
    );
    _prompt = route;
    _navigator = navigator;
    _promptPhase = phase;
    unawaited(
      navigator.push(route).then((_) {
        if (!mounted || !identical(_prompt, route)) return;
        _prompt = null;
        _promptPhase = null;
        unawaited(_disconnect());
      }),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _removePrompt();
    _removeRebootPrompt();
    _removeXrayPrompt();
    _managedSection.currentState?.cancelDialogs();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final provider = serverConnectionControllerProvider(_target);
    final state = ref.watch(provider);
    final xrayProvider = xrayControllerProvider(_target);
    final xray = ref.watch(xrayProvider);
    final managed = ref.watch(managedConnectionsControllerProvider(_target));
    ref.listen(provider, (_, next) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncPrompt(ref.read(provider));
      });
    });
    return ServerDetailScreen(
      server: widget.server,
      busy:
          widget.busy ||
          _leaving ||
          _rebootPrompt != null ||
          _xrayPrompt != null,
      xray: xray,
      managedConnectionsBusy: managed.busy || _managedPromptBusy,
      vpnConnections: ManagedConnectionsSection(
        key: _managedSection,
        server: widget.server,
        onPromptChanged: (busy) {
          if (mounted) setState(() => _managedPromptBusy = busy);
        },
        blocked:
            widget.busy ||
            _leaving ||
            _refreshingServerData ||
            _xrayPrompt != null ||
            _rebootPrompt != null,
      ),
      onInstallXray: () => unawaited(_confirmXray(removing: false)),
      onRemoveXray: () => unawaited(_confirmXray(removing: true)),
      onRefreshServerData: () => unawaited(_refreshServerData()),
      onCreateVpnConnection: () => _managedSection.currentState?.openCreate(),
      refreshingServerData: _refreshingServerData,
      deleting: widget.deleting,
      error: widget.error,
      connection: state,
      onConnect: widget.busy || _leaving
          ? null
          : () => unawaited(ref.read(provider.notifier).connect()),
      onDisconnect: () => unawaited(_disconnect()),
      onReboot: () => unawaited(_confirmReboot()),
      onBack: () => unawaited(_leave(widget.onBack)),
      onEdit: () => unawaited(_leave(widget.onEdit)),
      onDelete: () => widget.onDelete(_disconnect),
    );
  }
}

ShapeBorder _promptShape(BuildContext context) => RoundedRectangleBorder(
  borderRadius: BorderRadius.circular(12),
  side: BorderSide(color: Theme.of(context).extension<AppPalette>()!.border),
);

class _HostKeyPrompt extends StatelessWidget {
  const new({
    required this.server,
    required this.keyValue,
    required this.onCancel,
    required this.onTrust,
    this.previousKey,
  });
  final Server server;
  final ServerHostKey keyValue;
  final ServerHostKey? previousKey;
  final VoidCallback onCancel;
  final VoidCallback onTrust;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final endpoint = keyValue.endpoint;
    final address = endpoint.ip.contains(':')
        ? '[${endpoint.ip}]:${endpoint.port}'
        : '${endpoint.ip}:${endpoint.port}';
    return AlertDialog(
      key: const Key('serverHostKeyDialog'),
      backgroundColor: Theme.of(context).extension<AppPalette>()!.surface,
      surfaceTintColor: Colors.transparent,
      shape: _promptShape(context),
      title: Text(
        previousKey == null ? l10n.verifyHostKey : l10n.hostKeyChanged,
      ),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(server.name),
            const SizedBox(height: 8),
            Text(address),
            const SizedBox(height: 16),
            Text(
              previousKey == null
                  ? l10n.hostKeyTrustDescription
                  : l10n.hostKeyChangedDescription,
            ),
            if (previousKey case final previous?) ...[
              const SizedBox(height: 16),
              Text(l10n.previousHostKey),
              Text(previous.type),
              SelectableText(previous.fingerprint),
              const SizedBox(height: 16),
              Text(l10n.newHostKey),
            ],
            const SizedBox(height: 16),
            Text(l10n.hostKeyType),
            Text(keyValue.type),
            const SizedBox(height: 16),
            Text(l10n.hostKeyFingerprint),
            SelectableText(keyValue.fingerprint),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('cancelHostKeyTrust'),
          onPressed: onCancel,
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const Key('confirmHostKeyTrust'),
          onPressed: onTrust,
          child: Text(
            previousKey == null ? l10n.trustHostKey : l10n.replaceHostKey,
          ),
        ),
      ],
    );
  }
}

class _PassphrasePrompt extends StatefulWidget {
  const new({
    required this.error,
    required this.onCancel,
    required this.onSubmit,
  });
  final ServerConnectionError? error;
  final VoidCallback onCancel;
  final ValueChanged<String> onSubmit;

  @override
  State<_PassphrasePrompt> createState() => _PassphrasePromptState();
}

class _PassphrasePromptState extends State<_PassphrasePrompt> {
  final _controller = TextEditingController();
  bool _submitted = false;

  void _submit() {
    if (_submitted) return;
    _submitted = true;
    final value = _controller.text;
    _controller.clear();
    widget.onSubmit(value);
  }

  @override
  void dispose() {
    _controller
      ..clear()
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    key: const Key('serverPassphraseDialog'),
    backgroundColor: Theme.of(context).extension<AppPalette>()!.surface,
    surfaceTintColor: Colors.transparent,
    shape: _promptShape(context),
    title: Text(context.l10n.enterPassphrase),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(context.l10n.passphraseDescription),
          const SizedBox(height: 16),
          TextField(
            key: const Key('serverPassphraseField'),
            controller: _controller,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            smartDashesType: SmartDashesType.disabled,
            smartQuotesType: SmartQuotesType.disabled,
            decoration: InputDecoration(
              labelText: context.l10n.enterPassphrase,
            ),
          ),
          if (widget.error != null) ...[
            const SizedBox(height: 16),
            Text(serverConnectionMessage(context, widget.error!)),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(
        key: const Key('cancelPassphrase'),
        onPressed: () {
          _controller.clear();
          widget.onCancel();
        },
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        key: const Key('submitPassphrase'),
        onPressed: _submit,
        child: Text(context.l10n.submitPassphrase),
      ),
    ],
  );
}

class _RebootPrompt extends StatefulWidget {
  const new({
    required this.server,
    required this.onCancel,
    required this.onConfirm,
  });
  final Server server;
  final VoidCallback onCancel;
  final ValueChanged<String?> onConfirm;

  @override
  State<_RebootPrompt> createState() => _RebootPromptState();
}

class _RebootPromptState extends State<_RebootPrompt> {
  final _controller = TextEditingController();
  bool _submitted = false;

  void _submit() {
    if (_submitted) return;
    _submitted = true;
    final password = _controller.text.isEmpty ? null : _controller.text;
    _controller.clear();
    widget.onConfirm(password);
  }

  @override
  void dispose() {
    _controller
      ..clear()
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    key: const Key('serverRebootDialog'),
    backgroundColor: Theme.of(context).extension<AppPalette>()!.surface,
    surfaceTintColor: Colors.transparent,
    shape: _promptShape(context),
    title: Text(context.l10n.confirmServerReboot),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(context.l10n.serverRebootConfirmation(widget.server.name)),
          const SizedBox(height: 12),
          Text(
            widget.server.authMethod == ServerAuthMethod.password
                ? context.l10n.sudoSavedPasswordDescription
                : context.l10n.sudoKeyPasswordDescription,
          ),
          const SizedBox(height: 16),
          TextField(
            key: const Key('serverSudoPasswordField'),
            controller: _controller,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            smartDashesType: SmartDashesType.disabled,
            smartQuotesType: SmartQuotesType.disabled,
            decoration: InputDecoration(
              labelText: context.l10n.sudoPasswordOptional,
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        key: const Key('cancelServerReboot'),
        onPressed: () {
          _controller.clear();
          widget.onCancel();
        },
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        key: const Key('confirmServerReboot'),
        onPressed: _submit,
        child: Text(context.l10n.restartServer),
      ),
    ],
  );
}
