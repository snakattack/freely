import 'dart:async';

import 'package:flutter/material.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/features/servers/application/server_state.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/presentation/server_validation_message.dart';
import 'package:freely/features/servers/presentation/server_widgets.dart';

class AddServerScreen extends StatefulWidget {
  const new({
    required this.onSave,
    required this.onSaved,
    required this.onCancel,
    required this.saving,
    this.loadDraft,
    super.key,
  });

  final Future<ServerSaveResult> Function(ServerDraft) onSave;
  final VoidCallback onSaved;
  final VoidCallback onCancel;
  final bool saving;
  final Future<ServerEditResult> Function()? loadDraft;

  @override
  State<AddServerScreen> createState() => _AddServerScreenState();
}

class _AddServerScreenState extends State<AddServerScreen> {
  final _nameController = TextEditingController();
  final _ipController = TextEditingController();
  final _portController = TextEditingController();
  final _userController = TextEditingController();
  final _passwordController = TextEditingController();
  final _sshPrivateKeyController = TextEditingController();
  ServerAuthMethod _authMethod = ServerAuthMethod.password;
  Map<ServerField, ServerValidationCode> _errors = const {};
  bool _saveFailed = false;
  bool _passwordVisible = false;
  bool _loadingDraft = false;
  bool _draftReady = false;
  bool _loadNotFound = false;
  bool _saveNotFound = false;
  bool _savePending = false;

  bool get _editing => widget.loadDraft != null;
  bool get _saving => widget.saving || _savePending;

  @override
  void initState() {
    super.initState();
    if (_editing) {
      _loadingDraft = true;
      unawaited(Future<void>.microtask(_loadDraft));
    }
  }

  Future<void> _loadDraft() async {
    if (!mounted) return;
    setState(() {
      _loadingDraft = true;
      _loadNotFound = false;
    });
    final result = await widget.loadDraft!();
    if (!mounted) return;
    setState(() {
      _loadingDraft = false;
      switch (result) {
        case ServerEditSuccess(:final draft):
          _nameController.text = draft.name;
          _ipController.text = draft.ip;
          _portController.text = draft.port;
          _userController.text = draft.user;
          _authMethod = draft.authMethod;
          _passwordController.text =
              draft.authMethod == ServerAuthMethod.password
              ? draft.password ?? ''
              : '';
          _sshPrivateKeyController.text =
              draft.authMethod == ServerAuthMethod.ssh
              ? draft.sshPrivateKey ?? ''
              : '';
          _draftReady = true;
        case ServerEditNotFound():
          _loadNotFound = true;
        case ServerEditStorageFailure():
          break;
        case ServerEditIgnored():
          break;
      }
    });
  }

  void _clearError(ServerField field) {
    if (!_errors.containsKey(field) && !_saveFailed && !_saveNotFound) return;
    setState(() {
      _errors = Map.of(_errors)..remove(field);
      _saveFailed = false;
      _saveNotFound = false;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    final draft = ServerDraft(
      name: _nameController.text,
      ip: _ipController.text,
      port: _portController.text,
      user: _userController.text,
      authMethod: _authMethod,
      password: _authMethod == ServerAuthMethod.password
          ? _passwordController.text
          : null,
      sshPrivateKey: _authMethod == ServerAuthMethod.ssh
          ? _sshPrivateKeyController.text
          : null,
    );
    setState(() {
      _saveFailed = false;
      _saveNotFound = false;
      _savePending = true;
    });
    final result = await widget.onSave(draft);
    if (!mounted) return;
    setState(() => _savePending = false);
    switch (result) {
      case ServerSaveSuccess():
        widget.onSaved();
      case ServerSaveValidationFailure(:final errors):
        setState(() => _errors = errors);
      case ServerSaveStorageFailure():
        setState(() => _saveFailed = true);
      case ServerSaveNotFound():
        setState(() => _saveNotFound = true);
      case ServerSaveIgnored():
        return;
    }
  }

  @override
  void dispose() {
    for (final controller in [
      _nameController,
      _ipController,
      _portController,
      _userController,
      _passwordController,
      _sshPrivateKeyController,
    ]) {
      controller
        ..clear()
        ..dispose();
    }
    super.dispose();
  }

  Widget _field({
    required String label,
    required Key key,
    required TextEditingController controller,
    required ServerField field,
    String? hint,
    TextInputType? keyboardType,
    bool secret = false,
    bool obscure = false,
    int maxLines = 1,
    Widget? suffixIcon,
  }) {
    final palette = Theme.of(context).extension<AppPalette>()!;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: palette.border),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.titleSmall
              ?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        TextField(
          key: key,
          controller: controller,
          keyboardType: keyboardType,
          maxLines: maxLines,
          obscureText: obscure,
          autocorrect: !secret,
          enableSuggestions: !secret,
          smartDashesType: secret ? SmartDashesType.disabled : null,
          smartQuotesType: secret ? SmartQuotesType.disabled : null,
          decoration: InputDecoration(
            hintText: hint,
            errorText: serverValidationMessage(context, _errors[field]),
            filled: true,
            fillColor: palette.surface,
            border: border,
            enabledBorder: border,
            focusedBorder: border.copyWith(
              borderSide: BorderSide(color: palette.green, width: 1.5),
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 14,
            ),
            suffixIcon: suffixIcon,
          ),
          onChanged: (_) => _clearError(field),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<AppPalette>()!;
    final textTheme = Theme.of(context).textTheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && !_saving) widget.onCancel();
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 600;
          final nameField = _field(
            label: context.l10n.serverName,
            key: const Key('serverNameField'),
            controller: _nameController,
            field: ServerField.name,
            hint: context.l10n.serverNameHint,
          );
          final ipField = _field(
            label: context.l10n.serverIp,
            key: const Key('serverIpField'),
            controller: _ipController,
            field: ServerField.ip,
            hint: '192.0.2.10',
            keyboardType: TextInputType.url,
          );
          final portField = _field(
            label: context.l10n.serverPort,
            key: const Key('serverPortField'),
            controller: _portController,
            field: ServerField.port,
            hint: '22',
            keyboardType: TextInputType.number,
          );
          final userField = _field(
            label: context.l10n.serverUser,
            key: const Key('serverUserField'),
            controller: _userController,
            field: ServerField.user,
            hint: 'root',
          );
          return Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: constraints.maxWidth,
              child: Column(
                key: Key(_editing ? 'editServerScreen' : 'addServerScreen'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _saving ? null : widget.onCancel,
                      icon: const Icon(Icons.arrow_back_rounded, size: 20),
                      label: Text(
                        _editing
                            ? context.l10n.backToServer
                            : context.l10n.servers,
                      ),
                      style: TextButton.styleFrom(
                        foregroundColor: palette.mutedText,
                        padding: EdgeInsets.zero,
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    _editing ? context.l10n.editServer : context.l10n.addServer,
                    key: const Key('addServerHeading'),
                    style: textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _editing
                        ? context.l10n.editServerDescription
                        : context.l10n.serverFormDescription,
                    style: textTheme.bodyLarge?.copyWith(
                      color: palette.mutedText,
                    ),
                  ),
                  const SizedBox(height: 28),
                  if (_editing && !_draftReady)
                    Column(
                      key: const Key('serverEditLoadState'),
                      children: [
                        if (_loadingDraft)
                          Column(
                            children: [
                              const CircularProgressIndicator(),
                              const SizedBox(height: 16),
                              Text(context.l10n.serverEditLoading),
                            ],
                          )
                        else ...[
                          Text(
                            _loadNotFound
                                ? context.l10n.serverNotFound
                                : context.l10n.serverEditLoadFailure,
                          ),
                          const SizedBox(height: 16),
                          OutlinedButton(
                            key: const Key('retryServerEdit'),
                            onPressed: _loadDraft,
                            child: Text(context.l10n.retry),
                          ),
                        ],
                        TextButton(
                          key: const Key('cancelServerEditLoad'),
                          onPressed: widget.onCancel,
                          child: Text(context.l10n.cancel),
                        ),
                      ],
                    )
                  else
                    Container(
                      key: const Key('serverFormPanel'),
                      padding: EdgeInsets.all(narrow ? 18 : 28),
                      decoration: BoxDecoration(
                        color: palette.surface,
                        border: Border.all(color: palette.border),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            context.l10n.serverDetails,
                            style: textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 24),
                          nameField,
                          const SizedBox(height: 20),
                          if (narrow) ...[
                            ipField,
                            const SizedBox(height: 20),
                            portField,
                          ] else
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(flex: 3, child: ipField),
                                const SizedBox(width: 16),
                                Expanded(flex: 2, child: portField),
                              ],
                            ),
                          const SizedBox(height: 20),
                          userField,
                          const SizedBox(height: 20),
                          Text(
                            context.l10n.authMethod,
                            style: textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          SegmentedButton<ServerAuthMethod>(
                            key: const Key('serverAuthMethodField'),
                            segments: [
                              ButtonSegment(
                                value: ServerAuthMethod.password,
                                label: Text(context.l10n.password),
                              ),
                              ButtonSegment(
                                value: ServerAuthMethod.ssh,
                                label: Text(context.l10n.sshKey),
                              ),
                            ],
                            selected: {_authMethod},
                            showSelectedIcon: false,
                            style: ButtonStyle(
                              backgroundColor: WidgetStateProperty.resolveWith(
                                (states) =>
                                    states.contains(WidgetState.selected)
                                    ? palette.greenSurface
                                    : palette.surface,
                              ),
                              foregroundColor: WidgetStateProperty.resolveWith(
                                (states) =>
                                    states.contains(WidgetState.selected)
                                    ? palette.green
                                    : null,
                              ),
                              side: WidgetStatePropertyAll(
                                BorderSide(color: palette.greenBorder),
                              ),
                            ),
                            onSelectionChanged: (selection) {
                              final method = selection.first;
                              if (method == _authMethod) return;
                              _passwordController.clear();
                              _sshPrivateKeyController.clear();
                              setState(() {
                                _authMethod = method;
                                _passwordVisible = false;
                                _errors = const {};
                                _saveFailed = false;
                              });
                            },
                          ),
                          const SizedBox(height: 20),
                          if (_authMethod == ServerAuthMethod.password)
                            _field(
                              label: context.l10n.password,
                              key: const Key('serverPasswordField'),
                              controller: _passwordController,
                              field: ServerField.password,
                              secret: true,
                              obscure: !_passwordVisible,
                              suffixIcon: IconButton(
                                tooltip: _passwordVisible
                                    ? context.l10n.hidePassword
                                    : context.l10n.showPassword,
                                onPressed: () => setState(
                                  () => _passwordVisible = !_passwordVisible,
                                ),
                                icon: Icon(
                                  _passwordVisible
                                      ? Icons.visibility_off_outlined
                                      : Icons.visibility_outlined,
                                ),
                              ),
                            )
                          else
                            _field(
                              label: context.l10n.sshPrivateKey,
                              key: const Key('serverSshKeyField'),
                              controller: _sshPrivateKeyController,
                              field: ServerField.sshPrivateKey,
                              keyboardType: TextInputType.multiline,
                              maxLines: 5,
                              secret: true,
                            ),
                          if (_saveFailed || _saveNotFound) ...[
                            const SizedBox(height: 18),
                            Text(
                              _saveNotFound
                                  ? context.l10n.serverNotFound
                                  : context.l10n.serverSaveFailure,
                              key: const Key('serverSaveError'),
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ],
                          const SizedBox(height: 28),
                          FilledButton(
                            key: const Key('saveServerButton'),
                            onPressed: _saving ? null : _save,
                            style: FilledButton.styleFrom(
                              backgroundColor: serverActionColor(context),
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                              padding: const EdgeInsets.symmetric(vertical: 16),
                            ),
                            child: Text(context.l10n.saveServer),
                          ),
                          const SizedBox(height: 8),
                          TextButton(
                            onPressed: _saving ? null : widget.onCancel,
                            child: Text(context.l10n.cancel),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 20),
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: palette.greenSurface,
                      border: Border.all(color: palette.greenBorder),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.lock_outline_rounded, color: palette.green),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            context.l10n.storageNotice,
                            style: textTheme.bodyMedium,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
