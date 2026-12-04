import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:freely/features/connections/data/vless_reality_profile_importer.dart';
import 'package:freely/features/connections/domain/connection_profile.dart';
import 'package:freely/features/xray_connections/protocols/vless_reality/vless_reality_handler.dart';

const _uuid = '12345678-1234-4234-8234-123456789abc';
String _uri({
  String host = 'vpn.example.com',
  String name = 'Alice',
  String? query,
}) =>
    'vless://$_uuid@$host:443?${query ?? 'encryption=none&flow=xtls-rprx-vision&type=tcp&security=reality&fp=chrome&sni=www.microsoft.com&pbk=${'A' * 43}&sid=abcdef0123456789'}#${Uri.encodeComponent(name)}';

void main() {
  const importer = VlessRealityProfileImporter();
  for (final host in ['192.0.2.2', '[2001:db8::2]', 'vpn.example.com']) {
    test(
      'imports current exported URI for $host with encoded display name',
      () {
        final configuration = VlessRealityConfiguration(
          port: 8443,
          uuid: _uuid,
          privateKey: 'C' * 43,
          publicKey: 'A' * 43,
          shortId: 'abcdef0123456789',
          targetAddress: '1.1.1.1',
          serverName: 'www.microsoft.com',
          listen: '0.0.0.0',
        );
        const handler = VlessRealityHandler();
        final previous = handler.decode(
          2,
          configuration.encode(),
          tag: 'freely-synthetic',
        );
        final prepared = handler.addUser(
          previous,
          tag: 'freely-synthetic',
          id: 'a' * 32,
          name: 'Иван & Alice / 🔒',
        );
        final address = host.replaceAll('[', '').replaceAll(']', '');
        final export = handler.exportUser(
          prepared,
          userId: 'a' * 32,
          serverAddress: address,
        );
        final profile = importer.parse(export);
        final data = jsonDecode(prepared.payload) as Map<String, dynamic>;
        final user = (data['users'] as List).single as Map<String, dynamic>;
        expect(profile.address, address);
        expect(profile.port, 8443);
        expect(profile.name, 'Иван & Alice / 🔒');
        expect(profile.parameters.uuid, user['uuid']);
        expect(profile.parameters.publicKey, configuration.publicKey);
        expect(profile.parameters.shortId, configuration.shortId);
        expect(profile.parameters.serverName, configuration.serverName);
        expect(profile.parameters.transport, 'tcp');
        expect(profile.parameters.flow, 'xtls-rprx-vision');
        expect(profile.toString(), isNot(contains(profile.parameters.uuid)));
        expect(
          profile.parameters.toString(),
          isNot(contains(configuration.publicKey)),
        );
      },
    );
  }
  test('documented encryption and domain SNI defaults normalize RAW alias', () {
    final imported = importer.parse(
      _uri(
        query:
            'flow=xtls-rprx-vision&type=raw&security=reality&fp=chrome&'
            'pbk=${'A' * 43}&sid=',
      ),
    );
    expect(imported.parameters.encryption, 'none');
    expect(imported.parameters.serverName, 'vpn.example.com');
    expect(imported.parameters.shortId, '');
    expect(imported.parameters.transport, 'tcp');
    expect(importer.parse(_uri().split('#').first).name, 'vpn.example.com');
  });
  test('URL components decode once without form-style plus interpretation', () {
    expect(importer.parse(_uri(name: 'Alice + %25')).name, 'Alice + %25');
    expect(
      importer.parse(_uri().replaceFirst('#Alice', '#Alice+Bob')).name,
      'Alice+Bob',
    );
  });
  final invalid = <String>[
    '',
    'vless://$_uuid@vpn.example.com?security=reality',
    _uri(host: '999.1.1.1'),
    _uri(host: 'bad_host.example.com'),
    _uri(host: '2001:db8::2'),
    _uri().replaceFirst(':443?', ':0?'),
    _uri().replaceFirst(':443?', ':65536?'),
    _uri().replaceFirst(_uuid, 'not-a-uuid'),
    _uri().replaceFirst('#Alice', '#bad%zz'),
    _uri().replaceFirst('#Alice', '#bad%C3%28'),
    _uri().replaceFirst('#Alice', '#bad%0Aname'),
    _uri().replaceFirst('#Alice', '#bad%C2%85name'),
    _uri(name: 'x' * 121),
    _uri().replaceFirst('sid=abcdef0123456789', 'sid=a'),
    _uri().replaceFirst('sid=abcdef0123456789', 'sid=abcdef0123456789ab'),
    _uri().replaceFirst('pbk=${'A' * 43}', 'pbk=invalid'),
    _uri().replaceFirst('&sid=', '&sni=other.example.com&sid='),
    _uri().replaceFirst('&sid=', '&%73ni=other.example.com&sid='),
    _uri().replaceFirst('&sid=', '&sid=').replaceFirst('#', '&sid=#'),
    _uri().replaceFirst('?encryption', '/?encryption'),
    _uri(host: '192.0.2.2').replaceFirst('&sni=www.microsoft.com', ''),
  ];
  for (var index = 0; index < invalid.length; index++) {
    test('rejects invalid or ambiguous input $index with safe error', () {
      expect(
        () => importer.parse(invalid[index]),
        throwsA(
          isA<ConnectionProfileException>()
              .having((e) => e.code, 'code', ConnectionProfileError.invalidUri)
              .having((e) => e.toString(), 'redacted', isNot(contains(_uuid))),
        ),
      );
    });
  }
  for (final value in [
    _uri().replaceFirst('vless://', 'vmess://'),
    _uri().replaceFirst('security=reality', 'security=tls'),
    _uri().replaceFirst('type=tcp', 'type=ws'),
    _uri().replaceFirst('encryption=none', 'encryption=mlkem768x25519plus'),
    _uri().replaceFirst('flow=xtls-rprx-vision', 'flow='),
    _uri().replaceFirst('fp=chrome', 'fp=firefox'),
    _uri().replaceFirst('&fp=chrome', ''),
    _uri().replaceFirst('&type=tcp', ''),
    _uri().replaceFirst('#', '&allowInsecure=1#'),
  ]) {
    test('rejects unsupported semantics without raw input in errors', () {
      expect(
        () => importer.parse(value),
        throwsA(
          isA<ConnectionProfileException>()
              .having((e) => e.code, 'code', ConnectionProfileError.unsupported)
              .having((e) => e.toString(), 'redacted', isNot(contains('pbk='))),
        ),
      );
    });
  }
  test('safe profile summary and detail strings redact protocol material', () {
    final imported = importer.parse(_uri());
    final summary = ConnectionProfileSummary(
      id: 'a' * 32,
      typeId: 'vless-reality',
      address: imported.address,
      port: imported.port,
      name: imported.name,
      revision: DateTime.utc(2026),
    );
    final profile = ConnectionProfile(
      summary: summary,
      parameters: imported.parameters,
    );
    expect(summary.typeLabel, 'VLESS + REALITY');
    for (final text in [
      summary.toString(),
      profile.toString(),
      profile.parameters.toString(),
    ]) {
      expect(text, isNot(contains(_uuid)));
      expect(text, isNot(contains('A' * 43)));
      expect(text, isNot(contains('abcdef0123456789')));
    }
  });
}
