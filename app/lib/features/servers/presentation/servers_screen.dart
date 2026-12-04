import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/core/widgets/empty_state.dart';
import 'package:freely/features/servers/application/server_state.dart';
import 'package:freely/features/servers/application/servers_controller.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/presentation/add_server_screen.dart';
import 'package:freely/features/servers/presentation/server_connection_boundary.dart';
import 'package:freely/features/servers/presentation/server_widgets.dart';

class ServersScreen extends ConsumerStatefulWidget {
  const new({super.key});

  @override
  ConsumerState<ServersScreen> createState() => _ServersScreenState();
}

class _ServersScreenState extends ConsumerState<ServersScreen> {
  _ServerView _view = _ServerView.list;
  int? _serverId;
  bool _confirmingDelete = false;
  bool _preparingDelete = false;
  bool _deleteFailed = false;
  bool _deleteNotFound = false;

  void _resetScroll() => Scrollable.maybeOf(context)?.position.jumpTo(0);

  void _navigate(_ServerView view, {int? serverId}) {
    _resetScroll();
    setState(() {
      _view = view;
      if (serverId != null) _serverId = serverId;
      _deleteFailed = false;
      _deleteNotFound = false;
    });
  }

  void _openForm() {
    final current = ref.read(serversControllerProvider).asData?.value;
    if (current == null || current.busy) return;
    _navigate(_ServerView.add);
  }

  void _closeForm() => _navigate(
    _view == _ServerView.edit ? _ServerView.detail : _ServerView.list,
  );

  Future<void> _confirmDelete(
    Server server, {
    required Future<void> Function() beforeDelete,
  }) async {
    final current = ref.read(serversControllerProvider).asData?.value;
    if (_confirmingDelete || current == null || current.busy) return;
    _confirmingDelete = true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        final palette = Theme.of(context).extension<AppPalette>()!;
        return AlertDialog(
          key: const Key('deleteServerDialog'),
          backgroundColor: palette.surface,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: palette.border),
          ),
          title: Text(context.l10n.deleteServerTitle),
          content: Text(context.l10n.deleteServerConfirmation(server.name)),
          actions: [
            TextButton(
              key: const Key('cancelDeleteServer'),
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(context.l10n.cancel),
            ),
            FilledButton(
              key: const Key('confirmDeleteServer'),
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(context.l10n.deleteServer),
            ),
          ],
        );
      },
    );
    if (!mounted ||
        confirmed != true ||
        _view != _ServerView.detail ||
        _serverId != server.id) {
      _confirmingDelete = false;
      return;
    }
    setState(() => _preparingDelete = true);
    await beforeDelete();
    if (!mounted || _view != _ServerView.detail || _serverId != server.id) {
      _confirmingDelete = false;
      return;
    }
    final result = await ref
        .read(serversControllerProvider.notifier)
        .deleteServer(server.id);
    _confirmingDelete = false;
    if (!mounted || _view != _ServerView.detail || _serverId != server.id) {
      return;
    }
    setState(() => _preparingDelete = false);
    switch (result) {
      case ServerDeleteSuccess():
        _navigate(_ServerView.list);
      case ServerDeleteStorageFailure():
        setState(() => _deleteFailed = true);
      case ServerDeleteNotFound():
        setState(() => _deleteNotFound = true);
      case ServerDeleteIgnored():
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final serverState = ref.watch(serversControllerProvider);
    final current = serverState.asData?.value;
    final servers = current?.servers ?? const [];
    final selected = servers
        .where((server) => server.id == _serverId)
        .firstOrNull;
    if (_view == _ServerView.add || _view == _ServerView.edit) {
      return AddServerScreen(
        key: ValueKey(_view == _ServerView.edit ? 'edit-$_serverId' : 'add'),
        loadDraft: _view == _ServerView.edit
            ? () => ref
                  .read(serversControllerProvider.notifier)
                  .readServerDraft(_serverId!)
            : null,
        onSave: _view == _ServerView.edit
            ? (draft) => ref
                  .read(serversControllerProvider.notifier)
                  .updateServer(_serverId!, draft)
            : ref.read(serversControllerProvider.notifier).addServer,
        saving: current?.saving ?? false,
        onSaved: _closeForm,
        onCancel: _closeForm,
      );
    }
    if (_view == _ServerView.detail && selected != null) {
      return ServerConnectionBoundary(
        key: ValueKey(selected.id),
        server: selected,
        busy: _preparingDelete || (current?.busy ?? true),
        deleting: _preparingDelete || (current?.deleting ?? false),
        error: _deleteNotFound
            ? context.l10n.serverNotFound
            : _deleteFailed
            ? context.l10n.serverDeleteFailure
            : null,
        onBack: () => _navigate(_ServerView.list),
        onEdit: () => _navigate(_ServerView.edit),
        onDelete: (disconnect) =>
            _confirmDelete(selected, beforeDelete: disconnect),
      );
    }
    final textTheme = Theme.of(context).textTheme;
    final heading = Text(
      context.l10n.servers,
      key: const Key('sectionHeading'),
      style: textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
    );
    final addButton = FilledButton.icon(
      key: const Key('addServerButton'),
      onPressed: current == null || current.busy ? null : _openForm,
      icon: const Icon(Icons.add_rounded),
      label: Text(context.l10n.addServer),
      style: FilledButton.styleFrom(
        backgroundColor: serverActionColor(context),
        foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (constraints.maxWidth < 350)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                heading,
                const SizedBox(height: 12),
                Align(alignment: Alignment.centerRight, child: addButton),
              ],
            )
          else
            Row(
              children: [
                Expanded(child: heading),
                const SizedBox(width: 16),
                addButton,
              ],
            ),
          const SizedBox(height: 72),
          if (serverState.isLoading)
            const Center(
              child: CircularProgressIndicator(key: Key('serverLoading')),
            )
          else if (serverState.hasError)
            Center(
              child: Column(
                children: [
                  Text(context.l10n.serverLoadFailure),
                  const SizedBox(height: 16),
                  OutlinedButton(
                    onPressed: ref
                        .read(serversControllerProvider.notifier)
                        .retry,
                    child: Text(context.l10n.retry),
                  ),
                ],
              ),
            )
          else if (servers.isEmpty)
            EmptyState(
              icon: Icons.dns_rounded,
              title: context.l10n.serversEmptyTitle,
              description: context.l10n.serversEmptyDescription,
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final server in servers)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: ServerCard(
                      server: server,
                      onTap: () =>
                          _navigate(_ServerView.detail, serverId: server.id),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

enum _ServerView { list, detail, add, edit }
