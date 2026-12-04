import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:freely/features/client_xray/data/xray_client_config.dart';
import 'package:freely/features/connections/domain/client_connection_runtime.dart';
import 'package:freely/features/connections/domain/connection_profile.dart';

const sessionId = '0123456789abcdef0123456789abcdef';
const parameters = VlessRealityParameters(
  uuid: '12345678-1234-1234-1234-123456789abc',
  serverName: 'example.org',
  publicKey: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
  shortId: '0123456789abcdef',
);

ConnectionProfile profile({
  String typeId = 'vless-reality',
  ConnectionProtocolParameters params = parameters,
  String address = 'vpn.example.org',
}) => ConnectionProfile(
  summary: ConnectionProfileSummary(
    id: 'profile-id',
    typeId: typeId,
    address: address,
    port: 443,
    name: 'Display name is not a tag',
    revision: DateTime.utc(2026, 10, 3),
  ),
  parameters: params,
);

XrayClientConfigBuilder builder({
  List<XrayOutboundAdapter> adapters = const [VlessRealityOutboundAdapter()],
  String id = sessionId,
  int port = 54321,
}) => XrayClientConfigBuilder(
  adapters: adapters,
  sessionIdFactory: () => id,
  proxyPortFactory: () => port,
);

Map<String, Object?> config(PreparedClientConnection prepared) => jsonDecode(
  (prepared as XrayPreparedClientConnection).toNativeRequest()['configuration']!
      as String,
) as Map<String, Object?>;

Map<String, Object?> object(Object? value) =>
    (value! as Map).cast<String, Object?>();
List<Object?> array(Object? value) => value! as List<Object?>;

class FakeParameters extends ConnectionProtocolParameters {
  const new();
}

class FakeAdapter implements XrayOutboundAdapter {
  @override
  String get typeId => 'fake';

  @override
  Map<String, Object?> build(ConnectionProfile profile) => {
    'tag': 'freely-proxy',
    'protocol': 'fake',
    'settings': <String, Object?>{},
  };
}

void main() {
  test(
    'maps the release VLESS REALITY contract and explicit routing',
    () async {
      final prepared = await builder().prepare(
        profile(),
        ClientConnectionMode.systemProxy,
      );
      final generated = config(prepared);
      expect(clientXrayVersion, 'v26.3.27');
      expect(generated['outbounds'], [
        {
          'tag': 'freely-proxy',
          'protocol': 'vless',
          'settings': {
            'vnext': [
              {
                'address': 'vpn.example.org',
                'port': 443,
                'users': [
                  {
                    'id': parameters.uuid,
                    'encryption': 'none',
                    'flow': 'xtls-rprx-vision',
                  },
                ],
              },
            ],
          },
          'streamSettings': {
            'network': 'tcp',
            'security': 'reality',
            'realitySettings': {
              'serverName': 'example.org',
              'fingerprint': 'chrome',
              'password': parameters.publicKey,
              'shortId': parameters.shortId,
            },
          },
        },
        {
          'tag': 'freely-block',
          'protocol': 'blackhole',
          'settings': <String, Object?>{},
        },
      ]);
      expect(generated['routing'], {
        'domainStrategy': 'AsIs',
        'rules': [
          {
            'type': 'field',
            'inboundTag': ['freely-http'],
            'outboundTag': 'freely-proxy',
          },
        ],
      });
      expect(generated['inbounds'], [
        {
          'tag': 'freely-http',
          'listen': '127.0.0.1',
          'port': 54321,
          'protocol': 'http',
          'settings': <String, Object?>{},
        },
      ]);
      expect(generated['log'], {
        'access': 'none',
        'error': 'none',
        'loglevel': 'none',
      });
      expect(prepared.profileRevision, DateTime.utc(2026, 10, 3));
      expect(prepared.toString(), isNot(contains(parameters.uuid)));
      expect(prepared.toString(), isNot(contains(parameters.publicKey)));
      expect(
        generated.keys,
        unorderedEquals(['log', 'inbounds', 'outbounds', 'routing']),
      );
    },
  );

  test('TUN uses only fields available in the pinned release', () async {
    final prepared = await builder().prepare(
      profile(),
      ClientConnectionMode.tun,
    );
    final generated = config(prepared);
    expect(array(generated['inbounds'])[1], {
      'tag': 'freely-tun',
      'protocol': 'tun',
      'port': 0,
      'settings': {'name': 'freely-$sessionId', 'MTU': 1500, 'userLevel': 0},
    });
    final rules = array(object(generated['routing'])['rules']);
    expect(object(rules.first)['inboundTag'], ['freely-http', 'freely-tun']);
  });

  test(
    'IPv6 endpoints remain addresses rather than URI bracket syntax',
    () async {
      final generated = config(
        await builder().prepare(
          profile(address: '2001:db8::1'),
          ClientConnectionMode.systemProxy,
        ),
      );
      final outbound = object(array(generated['outbounds']).first);
      final endpoints = array(object(outbound['settings'])['vnext']);
      expect(object(endpoints.first)['address'], '2001:db8::1');
    },
  );

  test(
    'opaque protocol adapters share preparation and mode lifecycle',
    () async {
      final prepared = await builder(adapters: [FakeAdapter()]).prepare(
        profile(typeId: 'fake', params: const FakeParameters()),
        ClientConnectionMode.tun,
      );
      expect(
        object(array(config(prepared)['outbounds']).first)['protocol'],
        'fake',
      );
      expect(prepared.profileId, 'profile-id');
      expect(prepared.mode, ClientConnectionMode.tun);
    },
  );

  test(
    'unsupported, ambiguous, invalid and privileged bind inputs fail safely',
    () async {
      final cases = [
        builder().prepare(profile(typeId: 'unknown'), ClientConnectionMode.tun),
        builder(adapters: [FakeAdapter(), FakeAdapter()]).prepare(
          profile(typeId: 'fake', params: const FakeParameters()),
          ClientConnectionMode.tun,
        ),
        builder().prepare(
          profile(params: const FakeParameters()),
          ClientConnectionMode.tun,
        ),
        builder().prepare(
          profile(address: 'bad/path'),
          ClientConnectionMode.tun,
        ),
        builder(id: '../escape').prepare(profile(), ClientConnectionMode.tun),
        builder(port: 80).prepare(profile(), ClientConnectionMode.tun),
        builder(port: 65536).prepare(profile(), ClientConnectionMode.tun),
      ];
      for (final result in cases) {
        await expectLater(result, throwsA(isA<ClientConnectionException>()));
      }
    },
  );
}
