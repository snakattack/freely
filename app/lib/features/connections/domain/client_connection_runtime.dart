import 'package:freely/features/connections/domain/connection_profile.dart';

enum ClientConnectionMode { tun, systemProxy }

enum ClientConnectionStatus {
  disconnected,
  connecting,
  connected,
  disconnecting,
  failed,
}

enum ClientConnectionError {
  invalidProfile,
  unsupportedProfile,
  outboundBuild,
  configValidation,
  runtimeMissing,
  runtimeIntegrity,
  runtimeVersion,
  runtimeStartup,
  runtimeExited,
  tunInitialization,
  routing,
  dnsProtection,
  leakProtection,
  proxySetup,
  connectivity,
  permissionDenied,
  storage,
  previousSession,
  recoveryFailed,
  conflict,
  busy,
  cancelled,
  unsupportedPlatform,
}

class ClientConnectionException implements Exception {
  const new(this.code, {this.recoveryRequired = false});

  final ClientConnectionError code;
  final bool recoveryRequired;

  @override
  String toString() => 'ClientConnectionException(${code.name})';
}

abstract class PreparedClientConnection {
  String get sessionId;
  String get profileId;
  DateTime get profileRevision;
  ClientConnectionMode get mode;
}

abstract class ClientConnectionConfigBuilder {
  Future<PreparedClientConnection> prepare(
    ConnectionProfile profile,
    ClientConnectionMode mode,
  );
}

class ClientRuntimeReadiness {
  const new({
    required this.sessionId,
    required this.mode,
    required this.runtimeAlive,
    required this.integrationReady,
    required this.trafficVerified,
  });

  final String sessionId;
  final ClientConnectionMode mode;
  final bool runtimeAlive;
  final bool integrationReady;
  final bool trafficVerified;

  bool get ready => runtimeAlive && integrationReady && trafficVerified;
}

class ClientRuntimeCleanup {
  const new({required this.verified});

  final bool verified;
}

class ClientRuntimeFailure {
  const new({
    required this.sessionId,
    required this.error,
    required this.recoveryRequired,
  });

  final String sessionId;
  final ClientConnectionError error;
  final bool recoveryRequired;
}

abstract class ClientConnectionRuntime {
  Stream<ClientRuntimeFailure> get failures;

  Future<ClientRuntimeCleanup> recover();
  Future<ClientRuntimeReadiness> connect(
    PreparedClientConnection configuration,
  );
  Future<ClientRuntimeCleanup> disconnect();
  Future<void> dispose();
}
