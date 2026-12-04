import 'package:flutter/material.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/features/connections/domain/client_connection_runtime.dart';
import 'package:freely/features/connections/domain/connection_profile.dart';

String clientProfileMessage(
  BuildContext context,
  ConnectionProfileError error,
) {
  final l10n = context.l10n;
  return switch (error) {
    ConnectionProfileError.invalidUri => l10n.clientInvalidUri,
    ConnectionProfileError.unsupported => l10n.clientUnsupported,
    ConnectionProfileError.storage => l10n.clientStorageFailure,
    ConnectionProfileError.notFound => l10n.clientProfileNotFound,
  };
}

String clientStatusMessage(
  BuildContext context,
  ClientConnectionStatus status,
) {
  final l10n = context.l10n;
  return switch (status) {
    ClientConnectionStatus.disconnected => l10n.clientDisconnected,
    ClientConnectionStatus.connecting => l10n.clientConnecting,
    ClientConnectionStatus.connected => l10n.clientConnected,
    ClientConnectionStatus.disconnecting => l10n.clientDisconnecting,
    ClientConnectionStatus.failed => l10n.clientFailed,
  };
}

String clientConnectionMessage(
  BuildContext context,
  ClientConnectionError error,
) {
  final l10n = context.l10n;
  return switch (error) {
    ClientConnectionError.invalidProfile => l10n.clientInvalidUri,
    ClientConnectionError.unsupportedProfile ||
    ClientConnectionError.unsupportedPlatform => l10n.clientUnsupported,
    ClientConnectionError.outboundBuild => l10n.clientBuildFailure,
    ClientConnectionError.configValidation => l10n.clientValidationFailure,
    ClientConnectionError.runtimeMissing ||
    ClientConnectionError.runtimeIntegrity ||
    ClientConnectionError.runtimeVersion => l10n.clientRuntimeUnavailable,
    ClientConnectionError.runtimeStartup ||
    ClientConnectionError.runtimeExited => l10n.clientStartupFailure,
    ClientConnectionError.tunInitialization => l10n.clientTunFailure,
    ClientConnectionError.routing => l10n.clientRoutingFailure,
    ClientConnectionError.dnsProtection => l10n.clientDnsFailure,
    ClientConnectionError.leakProtection => l10n.clientProtectionFailure,
    ClientConnectionError.proxySetup => l10n.clientProxyFailure,
    ClientConnectionError.connectivity => l10n.clientConnectivityFailure,
    ClientConnectionError.permissionDenied => l10n.clientPrivilegeFailure,
    ClientConnectionError.storage => l10n.clientStorageFailure,
    ClientConnectionError.previousSession ||
    ClientConnectionError.recoveryFailed ||
    ClientConnectionError.conflict => l10n.clientRecoveryRequired,
    ClientConnectionError.busy => l10n.clientBusy,
    ClientConnectionError.cancelled => l10n.clientDisconnected,
  };
}
