import 'dart:convert';
import 'dart:math';

import 'package:freely/features/connections/data/vless_reality_profile_importer.dart';
import 'package:freely/features/connections/domain/client_connection_runtime.dart';
import 'package:freely/features/connections/domain/connection_profile.dart';

const clientXrayVersion = 'v26.3.27';

abstract class XrayOutboundAdapter {
  String get typeId;
  Map<String, Object?> build(ConnectionProfile profile);
}

class VlessRealityOutboundAdapter implements XrayOutboundAdapter {
  const new();

  @override
  String get typeId => 'vless-reality';

  @override
  Map<String, Object?> build(ConnectionProfile profile) {
    final parameters = profile.parameters;
    final summary = profile.summary;
    if (summary.typeId != typeId ||
        parameters is! VlessRealityParameters ||
        !VlessRealityProfileImporter.validParameters(parameters) ||
        VlessRealityProfileImporter.normalizeAddress(summary.address) == null ||
        summary.port < 1 ||
        summary.port > 65535) {
      throw const ClientConnectionException(
        ClientConnectionError.outboundBuild,
      );
    }
    return {
      'tag': 'freely-proxy',
      'protocol': 'vless',
      'settings': {
        'vnext': [
          {
            'address': summary.address,
            'port': summary.port,
            'users': [
              {
                'id': parameters.uuid,
                'encryption': parameters.encryption,
                'flow': parameters.flow,
              },
            ],
          },
        ],
      },
      'streamSettings': {
        'network': parameters.transport,
        'security': 'reality',
        'realitySettings': {
          'serverName': parameters.serverName,
          'fingerprint': parameters.fingerprint,
          'password': parameters.publicKey,
          'shortId': parameters.shortId,
        },
      },
    };
  }
}

class XrayPreparedClientConnection implements PreparedClientConnection {
  new _(
    this._configuration, {
    required this.sessionId,
    required this.profileId,
    required this.profileRevision,
    required this.mode,
    required this.proxyPort,
  });

  @override
  final String sessionId;
  @override
  final String profileId;
  @override
  final DateTime profileRevision;
  @override
  final ClientConnectionMode mode;
  final int proxyPort;
  final String _configuration;

  Map<String, Object?> toNativeRequest() => {
    'sessionId': sessionId,
    'mode': mode.name,
    'configuration': _configuration,
    'proxyPort': proxyPort,
  };

  @override
  String toString() => 'XrayPreparedClientConnection($sessionId, ${mode.name})';
}

class XrayClientConfigBuilder implements ClientConnectionConfigBuilder {
  new({
    List<XrayOutboundAdapter> adapters = const [VlessRealityOutboundAdapter()],
    String Function()? sessionIdFactory,
    int Function()? proxyPortFactory,
  }) : _adapters = List.unmodifiable(adapters),
       _sessionIdFactory = sessionIdFactory ?? _sessionId,
       _proxyPortFactory = proxyPortFactory ?? _proxyPort;

  final List<XrayOutboundAdapter> _adapters;
  final String Function() _sessionIdFactory;
  final int Function() _proxyPortFactory;

  static String _sessionId() => List.generate(
    16,
    (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  static int _proxyPort() => 49152 + Random.secure().nextInt(16384);

  @override
  Future<PreparedClientConnection> prepare(
    ConnectionProfile profile,
    ClientConnectionMode mode,
  ) async {
    try {
      final matches = _adapters.where(
        (a) => a.typeId == profile.summary.typeId,
      );
      if (matches.length != 1) {
        throw const ClientConnectionException(
          ClientConnectionError.unsupportedProfile,
        );
      }
      final sessionId = _sessionIdFactory();
      final proxyPort = _proxyPortFactory();
      if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(sessionId) ||
          proxyPort < 1024 ||
          proxyPort > 65535) {
        throw const ClientConnectionException(
          ClientConnectionError.outboundBuild,
        );
      }
      final inbounds = <Map<String, Object?>>[
        {
          'tag': 'freely-http',
          'listen': '127.0.0.1',
          'port': proxyPort,
          'protocol': 'http',
          'settings': <String, Object?>{},
        },
        if (mode == ClientConnectionMode.tun)
          {
            'tag': 'freely-tun',
            'protocol': 'tun',
            'port': 0,
            'settings': {
              'name': 'freely-$sessionId',
              'MTU': 1500,
              'userLevel': 0,
            },
          },
      ];
      final configuration = jsonEncode({
        'log': {'access': 'none', 'error': 'none', 'loglevel': 'none'},
        'inbounds': inbounds,
        'outbounds': [
          matches.single.build(profile),
          {
            'tag': 'freely-block',
            'protocol': 'blackhole',
            'settings': <String, Object?>{},
          },
        ],
        'routing': {
          'domainStrategy': 'AsIs',
          'rules': [
            {
              'type': 'field',
              'inboundTag': [
                'freely-http',
                if (mode == ClientConnectionMode.tun) 'freely-tun',
              ],
              'outboundTag': 'freely-proxy',
            },
          ],
        },
      });
      return XrayPreparedClientConnection._(
        configuration,
        sessionId: sessionId,
        profileId: profile.summary.id,
        profileRevision: profile.summary.revision,
        mode: mode,
        proxyPort: proxyPort,
      );
    } on ClientConnectionException {
      rethrow;
    } on Object {
      throw const ClientConnectionException(
        ClientConnectionError.outboundBuild,
      );
    }
  }
}
