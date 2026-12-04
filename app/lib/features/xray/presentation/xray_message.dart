import 'package:flutter/widgets.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/features/servers/presentation/server_connection_message.dart';
import 'package:freely/features/xray/application/xray_controller.dart';
import 'package:freely/features/xray/domain/xray_deployment.dart';

String? xrayMessage(BuildContext context, XrayState state) {
  final l10n = context.l10n;
  if (state.outcome == XrayOutcome.unknown) return l10n.xrayOutcomeUnknown;
  if (state.connectionError case final error?) {
    return serverConnectionMessage(context, error);
  }
  if (state.error case final error?) {
    return switch (error) {
      XrayDeploymentError.invalidSudoPassword => l10n.invalidSudoPasswordError,
      XrayDeploymentError.commandFailed => l10n.xrayCheckFailed,
      XrayDeploymentError.installedVersionMismatch => l10n.xrayVersionMismatch,
      XrayDeploymentError.installationChanged ||
      XrayDeploymentError.invalidExpectedVersion =>
        l10n.xrayInstallationChanged,
      XrayDeploymentError.unsupportedInstallation ||
      XrayDeploymentError.unknownInstallation =>
        l10n.xrayUnsupportedInstallation,
      XrayDeploymentError.executableStillAvailable => l10n.xrayStillAvailable,
      _ => l10n.xrayActionFailed,
    };
  }
  return switch (state.outcome) {
    XrayOutcome.installed => l10n.xrayInstallSuccess,
    XrayOutcome.alreadyInstalled => l10n.xrayAlreadyInstalled,
    XrayOutcome.versionMismatch => l10n.xrayVersionMismatch,
    XrayOutcome.removed => l10n.xrayRemoveSuccess,
    XrayOutcome.alreadyAbsent => l10n.xrayAlreadyAbsent,
    _ => null,
  };
}
