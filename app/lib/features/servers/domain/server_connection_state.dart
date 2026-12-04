import 'package:freely/features/servers/domain/server_endpoint.dart';

typedef ServerConnectionTarget = ({int serverId, DateTime updatedAt});

enum ServerConnectionPhase {
  idle,
  connecting,
  awaitingTrust,
  awaitingPassphrase,
  connected,
  rebooting,
  failed,
}

enum ServerConnectionError {
  storage,
  recordChanged,
  unreachable,
  timeout,
  hostKeyMismatch,
  authentication,
  passphraseRequired,
  unsupportedKey,
  invalidKey,
  invalidPassphrase,
  rebootUnsupported,
  rebootRejected,
  invalidSudoPassword,
}

enum ServerRebootOutcome { accepted, unconfirmed }

class ServerConnectionState {
  const new({
    this.phase = ServerConnectionPhase.idle,
    this.error,
    this.hostKeyChallenge,
    this.previousHostKey,
    this.rebootOutcome,
    this.operatingSystem,
    this.remoteOperationBusy = false,
  });

  final ServerConnectionPhase phase;
  final ServerConnectionError? error;
  final ServerHostKey? hostKeyChallenge;
  final ServerHostKey? previousHostKey;
  final ServerRebootOutcome? rebootOutcome;
  final String? operatingSystem;
  final bool remoteOperationBusy;

  bool get busy =>
      remoteOperationBusy ||
      phase == ServerConnectionPhase.connecting ||
      phase == ServerConnectionPhase.awaitingTrust ||
      phase == ServerConnectionPhase.awaitingPassphrase ||
      phase == ServerConnectionPhase.rebooting;

  bool get connected => phase == ServerConnectionPhase.connected;
}

class ServerConnectionException implements Exception {
  const new(this.code);

  final ServerConnectionError code;

  @override
  String toString() => 'ServerConnectionException(${code.name})';
}
