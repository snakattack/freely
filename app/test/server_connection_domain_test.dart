import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';

void main() {
  test('IPv6 equivalent text uses one canonical endpoint identity', () {
    final expected = ServerEndpoint(ip: '2001:db8::a', port: 22);
    for (final input in ['2001:0DB8:0:0:0:0:0:000A', '2001:db8::A']) {
      final endpoint = ServerEndpoint(ip: input, port: 22);
      expect(endpoint.ip, '2001:db8::a');
      expect(endpoint.matches(expected), isTrue);
    }
    expect(ServerEndpoint(ip: '::', port: 22).ip, '::');
    expect(ServerEndpoint(ip: '0:0:1:0:0:1:0:0', port: 22).ip, '::1:0:0:1:0:0');
    expect(
      ServerEndpoint(ip: '::ffff:192.0.2.1', port: 22).ip,
      '::ffff:c000:201',
    );
    expect(ServerEndpoint(ip: '192.0.2.1', port: 22).ip, '192.0.2.1');
  });

  test('accepted scoped IPv6 retains target scope during normalization', () {
    for (final input in ['fe80::1%3', 'fe80::1%eth0']) {
      if (InternetAddress.tryParse(input) != null) {
        final endpoint = ServerEndpoint(ip: input, port: 22);
        expect(
          endpoint.ip.endsWith(input.substring(input.indexOf('%'))),
          isTrue,
        );
      } else {
        expect(
          () => ServerEndpoint(ip: input, port: 22),
          throwsFormatException,
        );
      }
    }
  });

  test('endpoint validation does not accept DNS or invalid ports', () {
    for (final ip in ['node.example', '192.0.2.999', '']) {
      expect(() => ServerEndpoint(ip: ip, port: 22), throwsFormatException);
    }
    for (final port in [0, 65536]) {
      expect(
        () => ServerEndpoint(ip: '192.0.2.1', port: port),
        throwsFormatException,
      );
    }
  });

  test('pin fingerprint must be canonical SHA256 and is not hashed again', () {
    final endpoint = ServerEndpoint(ip: '192.0.2.1', port: 22);
    const fingerprint = 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
    final key = ServerHostKey(
      endpoint: endpoint,
      type: 'ssh-ed25519',
      fingerprint: fingerprint,
    );
    expect(key.fingerprint, fingerprint);
    expect(
      key.matches(
        ServerHostKey(
          endpoint: endpoint,
          type: 'rsa-sha2-512',
          fingerprint: fingerprint,
        ),
      ),
      isTrue,
    );
    for (final invalid in [
      'MD5:00:00',
      '$fingerprint=',
      fingerprint.replaceRange(49, 50, 'B'),
    ]) {
      expect(
        () => ServerHostKey(
          endpoint: endpoint,
          type: 'ssh-ed25519',
          fingerprint: invalid,
        ),
        throwsFormatException,
      );
    }
  });

  test('connection status depends on phase without measurements', () {
    expect(
      const ServerConnectionState(phase: ServerConnectionPhase.connected)
          .connected,
      isTrue,
    );
    expect(const ServerConnectionState().busy, isFalse);
    expect(
      const ServerConnectionState(phase: ServerConnectionPhase.awaitingTrust)
          .busy,
      isTrue,
    );
    expect(
      const ServerConnectionException(ServerConnectionError.authentication)
          .toString(),
      'ServerConnectionException(authentication)',
    );
  });
}
