import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';

typedef ServerConnectionTransportFactory = ServerConnectionTransport Function();

abstract class ServerConnectionTransport {
  Future<ServerHostKey> probe(ServerEndpoint endpoint);

  Future<ServerConnectionSession> connect({
    required ServerDraft credentials,
    required ServerHostKey trustedHostKey,
    String? passphrase,
  });

  Future<void> close();
}

abstract class ServerConnectionSession {
  Future<void> get done;

  Future<String?> readOperatingSystem();

  Future<ServerRebootOutcome> reboot({String? sudoPassword});

  Future<void> close();
}
