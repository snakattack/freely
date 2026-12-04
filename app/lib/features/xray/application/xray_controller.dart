import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:freely/features/servers/application/server_connection_controller.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/xray/data/ssh_xray_deployment.dart';
import 'package:freely/features/xray/domain/xray_deployment.dart';

enum XrayPresence { unknown, absent, installed }

enum XrayOperation { inspect, install, remove }

enum XrayOutcome {
  installed,
  alreadyInstalled,
  versionMismatch,
  removed,
  alreadyAbsent,
  unknown,
}

class XrayState {
  const new({
    this.presence = XrayPresence.unknown,
    this.version,
    this.operation,
    this.error,
    this.connectionError,
    this.outcome,
  });

  final XrayPresence presence;
  final String? version;
  final XrayOperation? operation;
  final XrayDeploymentError? error;
  final ServerConnectionError? connectionError;
  final XrayOutcome? outcome;
  bool get busy => operation != null;
}

final NotifierProviderFamily<XrayController, XrayState, ServerConnectionTarget>
xrayControllerProvider = NotifierProvider.autoDispose
    .family<XrayController, XrayState, ServerConnectionTarget>(
      XrayController.new,
    );

class XrayController extends Notifier<XrayState> {
  new(this.target);

  final ServerConnectionTarget target;
  int _generation = 0;

  @override
  XrayState build() {
    ref.onDispose(() => _generation++);
    final provider = serverConnectionControllerProvider(target);
    ref.listen(provider, (previous, next) {
      if (!next.connected) {
        _generation++;
        final uncertain =
            state.operation == XrayOperation.install ||
            state.operation == XrayOperation.remove;
        state = XrayState(
          outcome: uncertain || state.outcome == XrayOutcome.unknown
              ? XrayOutcome.unknown
              : null,
        );
      } else if (previous?.connected != true) {
        unawaited(Future<void>.microtask(refresh));
      }
    });
    if (ref.read(provider).connected) {
      unawaited(Future<void>.microtask(refresh));
    }
    return const XrayState();
  }

  bool _current(int generation) =>
      ref.mounted &&
      generation == _generation &&
      ref.read(serverConnectionControllerProvider(target)).connected;

  Future<void> refresh() => _run(XrayOperation.inspect);

  Future<void> install({String? sudoPassword}) async {
    if (state.presence != XrayPresence.absent) return;
    await _run(XrayOperation.install, sudoPassword: sudoPassword);
  }

  Future<void> remove({
    required String expectedVersion,
    String? sudoPassword,
  }) async {
    if (state.presence != XrayPresence.installed ||
        state.version != expectedVersion) {
      return;
    }
    await _run(
      XrayOperation.remove,
      sudoPassword: sudoPassword,
      expectedVersion: expectedVersion,
    );
  }

  Future<void> _run(
    XrayOperation operation, {
    String? sudoPassword,
    String? expectedVersion,
  }) async {
    if (!ref.mounted || state.busy) return;
    final connection = ref.read(serverConnectionControllerProvider(target));
    if (!connection.connected || connection.busy) return;
    final generation = ++_generation;
    state = XrayState(
      presence: state.presence,
      version: state.version,
      operation: operation,
    );
    try {
      final next = await ref
          .read(serverConnectionControllerProvider(target).notifier)
          .runRemoteOperation<XrayState>(
            (executor, password) async {
              final service = SshXrayDeployment(executor);
              if (operation == XrayOperation.inspect) {
                final version = await service.inspect();
                return XrayState(
                  presence: version == null
                      ? XrayPresence.absent
                      : XrayPresence.installed,
                  version: version,
                );
              }
              if (operation == XrayOperation.install) {
                final result = await service.deploy(sudoPassword: password);
                return XrayState(
                  presence: XrayPresence.installed,
                  version: result.installedVersion,
                  outcome: switch (result.status) {
                    XrayDeploymentStatus.installed => XrayOutcome.installed,
                    XrayDeploymentStatus.alreadyInstalled =>
                      XrayOutcome.alreadyInstalled,
                    XrayDeploymentStatus.versionMismatch =>
                      XrayOutcome.versionMismatch,
                  },
                );
              }
              final result = await service.remove(
                expectedVersion: expectedVersion!,
                sudoPassword: password,
              );
              return XrayState(
                presence: XrayPresence.absent,
                outcome: result.status == XrayRemovalStatus.removed
                    ? XrayOutcome.removed
                    : XrayOutcome.alreadyAbsent,
              );
            },
            privileged: operation != XrayOperation.inspect,
            sudoPassword: sudoPassword,
          );
      if (_current(generation)) state = next;
    } on XrayDeploymentException catch (error) {
      if (_current(generation)) {
        state = XrayState(
          error: error.code,
          outcome:
              operation != XrayOperation.inspect &&
                  error.commandSubmitted &&
                  (error.code == XrayDeploymentError.commandFailed ||
                      error.code == XrayDeploymentError.unknownInstallation ||
                      error.code == XrayDeploymentError.installerFailed ||
                      error.code == XrayDeploymentError.removalFailed)
              ? XrayOutcome.unknown
              : null,
        );
      }
    } on ServerConnectionException catch (error) {
      if (_current(generation)) state = XrayState(connectionError: error.code);
    } on Object {
      if (_current(generation)) {
        state = XrayState(
          error: XrayDeploymentError.commandFailed,
          outcome: operation == XrayOperation.inspect
              ? null
              : XrayOutcome.unknown,
        );
      }
    }
  }
}
