import 'package:flutter_test/flutter_test.dart';
import 'package:freely/features/servers/domain/server_model.dart';

void main() {
  const validPassword = ServerDraft(
    name: 'VPN node',
    ip: '192.0.2.10',
    port: '443',
    user: 'operator',
    authMethod: ServerAuthMethod.password,
    password: 'fake-password',
  );

  test('accepts IPv4 and IPv6 with valid ports and selected secrets', () {
    expect(validPassword.validate(), isEmpty);
    expect(
      const ServerDraft(
        name: 'VPN node',
        ip: '2001:db8::1',
        port: '65535',
        user: 'operator',
        authMethod: ServerAuthMethod.ssh,
        sshPrivateKey: 'fake-private-key',
      ).validate(),
      isEmpty,
    );
  });

  test('accepts both port limits for IPv4 and IPv6', () {
    for (final ip in ['192.0.2.10', '2001:db8::1']) {
      for (final port in ['1', '65535']) {
        expect(
          ServerDraft(
            name: 'VPN node',
            ip: ip,
            port: port,
            user: 'operator',
            authMethod: ServerAuthMethod.password,
            password: 'fake-password',
          ).validate(),
          isEmpty,
        );
      }
    }
  });

  test('rejects empty name, user, invalid address and port', () {
    for (final port in ['0', '65536', '1.5', 'abc', '']) {
      final errors = ServerDraft(
        name: ' ',
        ip: 'vpn.example.com',
        port: port,
        user: ' ',
        authMethod: ServerAuthMethod.password,
        password: ' ',
      ).validate();
      expect(errors, {
        ServerField.name: ServerValidationCode.nameRequired,
        ServerField.ip: ServerValidationCode.invalidIp,
        ServerField.port: ServerValidationCode.invalidPort,
        ServerField.user: ServerValidationCode.userRequired,
        ServerField.password: ServerValidationCode.passwordRequired,
      });
    }
  });

  test('requires only the selected authentication secret', () {
    expect(
      const ServerDraft(
        name: 'VPN node',
        ip: '2001:db8::1',
        port: '22',
        user: 'operator',
        authMethod: ServerAuthMethod.ssh,
        password: 'fake-password',
      ).validate(),
      {ServerField.sshPrivateKey: ServerValidationCode.sshPrivateKeyRequired},
    );
    expect(
      const ServerDraft(
        name: 'VPN node',
        ip: '192.0.2.10',
        port: '22',
        user: 'operator',
        authMethod: ServerAuthMethod.password,
        password: 'fake-password',
        sshPrivateKey: 'unused-fake-key',
      ).validate(),
      isEmpty,
    );
  });

  test('an unused SSH key does not satisfy the selected password', () {
    expect(
      const ServerDraft(
        name: 'VPN node',
        ip: '192.0.2.10',
        port: '22',
        user: 'operator',
        authMethod: ServerAuthMethod.password,
        password: ' ',
        sshPrivateKey: 'unused-fake-key',
      ).validate(),
      {ServerField.password: ServerValidationCode.passwordRequired},
    );
  });
}
