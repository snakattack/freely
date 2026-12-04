enum ConnectionProfileError { invalidUri, unsupported, storage, notFound }

class ConnectionProfileException implements Exception {
  const new(this.code);
  final ConnectionProfileError code;
  @override
  String toString() => 'ConnectionProfileException(${code.name})';
}

class ConnectionProfileSummary {
  const new({
    required this.id,
    required this.typeId,
    required this.address,
    required this.port,
    required this.name,
    required this.revision,
  });
  final String id;
  final String typeId;
  final String address;
  final int port;
  final String name;
  final DateTime revision;
  String get typeLabel =>
      typeId == 'vless-reality' ? 'VLESS + REALITY' : typeId;
  @override
  String toString() => 'ConnectionProfileSummary($id, $typeId)';
}

abstract class ConnectionProtocolParameters {
  const new();
}

class VlessRealityParameters extends ConnectionProtocolParameters {
  const new({
    required this.uuid,
    required this.serverName,
    required this.publicKey,
    required this.shortId,
    this.flow = 'xtls-rprx-vision',
    this.encryption = 'none',
    this.transport = 'tcp',
    this.fingerprint = 'chrome',
  });
  final String uuid;
  final String flow;
  final String encryption;
  final String transport;
  final String serverName;
  final String publicKey;
  final String shortId;
  final String fingerprint;
  @override
  String toString() => 'VlessRealityParameters';
}

class ConnectionProfile {
  const new({required this.summary, required this.parameters});
  final ConnectionProfileSummary summary;
  final ConnectionProtocolParameters parameters;
  @override
  String toString() => 'ConnectionProfile(${summary.id})';
}

abstract interface class ConnectionProfileRepository {
  Future<List<ConnectionProfileSummary>> list();
  Future<ConnectionProfile> read(String id);
  Future<ConnectionProfileSummary> importUri(String uri);
  Future<void> close();
}
