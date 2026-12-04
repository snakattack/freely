import 'dart:async';

import 'package:freely/features/connections/domain/client_connection_runtime.dart';
import 'package:freely/features/connections/domain/connection_profile.dart';

class FakeClientParameters extends ConnectionProtocolParameters {
  const new();
}

ConnectionProfile fakeClientProfile(
  String id, {
  String? name,
  String? address,
}) => ConnectionProfile(
  summary: ConnectionProfileSummary(
    id: id,
    typeId: 'synthetic',
    address: address ?? '192.0.2.1',
    port: 443,
    name: name ?? 'Synthetic $id',
    revision: DateTime.utc(2026),
  ),
  parameters: const FakeClientParameters(),
);

class FakeClientProfileRepository implements ConnectionProfileRepository {
  final List<ConnectionProfile> profiles = [
    fakeClientProfile('first'),
    fakeClientProfile('second'),
  ];
  ConnectionProfileError? importError;
  ConnectionProfileError? readError;
  int imports = 0;
  int reads = 0;
  @override
  Future<List<ConnectionProfileSummary>> list() async =>
      profiles.map((profile) => profile.summary).toList();
  @override
  Future<ConnectionProfile> read(String id) async {
    reads++;
    final error = readError;
    if (error != null) throw ConnectionProfileException(error);
    return profiles.singleWhere((profile) => profile.summary.id == id);
  }

  @override
  Future<ConnectionProfileSummary> importUri(String uri) async {
    imports++;
    final error = importError;
    if (error != null) throw ConnectionProfileException(error);
    final profile = fakeClientProfile(
      'imported-$imports',
      name: 'Imported profile',
    );
    profiles.add(profile);
    return profile.summary;
  }

  @override
  Future<void> close() async {}
}

class FakePreparedClientConnection extends PreparedClientConnection {
  new({
    required this.sessionId,
    required this.profileId,
    required this.profileRevision,
    required this.mode,
  });
  @override
  final String sessionId;
  @override
  final String profileId;
  @override
  final DateTime profileRevision;
  @override
  final ClientConnectionMode mode;
}

class FakeClientConfigBuilder extends ClientConnectionConfigBuilder {
  int prepares = 0;
  ClientConnectionError? error;
  Completer<void>? gate;
  @override
  Future<PreparedClientConnection> prepare(
    ConnectionProfile profile,
    ClientConnectionMode mode,
  ) async {
    prepares++;
    await gate?.future;
    final failure = error;
    if (failure != null) throw ClientConnectionException(failure);
    return FakePreparedClientConnection(
      sessionId: 'synthetic-session-$prepares',
      profileId: profile.summary.id,
      profileRevision: profile.summary.revision,
      mode: mode,
    );
  }
}

class FakeClientRuntime extends ClientConnectionRuntime {
  final events = StreamController<ClientRuntimeFailure>.broadcast(sync: true);
  bool recovered = true;
  ClientConnectionError? recoverError;
  bool cleaned = true;
  bool runtimeAlive = true;
  bool integrationReady = true;
  bool trafficVerified = true;
  String? wrongSession;
  ClientConnectionMode? wrongMode;
  int recoverCalls = 0;
  int connectCalls = 0;
  int disconnectCalls = 0;
  int disposeCalls = 0;
  PreparedClientConnection? configuration;
  Completer<ClientRuntimeReadiness>? connectGate;
  Completer<ClientRuntimeCleanup>? cleanupGate;
  @override
  Stream<ClientRuntimeFailure> get failures => events.stream;
  @override
  Future<ClientRuntimeCleanup> recover() async {
    recoverCalls++;
    final error = recoverError;
    if (error != null) throw ClientConnectionException(error);
    return ClientRuntimeCleanup(verified: recovered);
  }

  ClientRuntimeReadiness readiness() => ClientRuntimeReadiness(
    sessionId: wrongSession ?? configuration!.sessionId,
    mode: wrongMode ?? configuration!.mode,
    runtimeAlive: runtimeAlive,
    integrationReady: integrationReady,
    trafficVerified: trafficVerified,
  );
  @override
  Future<ClientRuntimeReadiness> connect(
    PreparedClientConnection configuration,
  ) async {
    connectCalls++;
    this.configuration = configuration;
    final gate = connectGate;
    return gate == null ? readiness() : await gate.future;
  }

  @override
  Future<ClientRuntimeCleanup> disconnect() async {
    disconnectCalls++;
    final gate = cleanupGate;
    return gate == null
        ? ClientRuntimeCleanup(verified: cleaned)
        : await gate.future;
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    await events.close();
  }
}
