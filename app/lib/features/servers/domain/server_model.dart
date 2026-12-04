import 'dart:io';

enum ServerAuthMethod {
  password('password'),
  ssh('ssh');

  new(this.value);

  final String value;

  static ServerAuthMethod fromValue(String value) =>
      ServerAuthMethod.values.firstWhere((method) => method.value == value);
}

enum ServerField { name, ip, port, user, password, sshPrivateKey }

enum ServerValidationCode {
  nameRequired,
  invalidIp,
  invalidPort,
  userRequired,
  passwordRequired,
  sshPrivateKeyRequired,
}

class ServerDraft {
  const new({
    required this.name,
    required this.ip,
    required this.port,
    required this.user,
    required this.authMethod,
    this.password,
    this.sshPrivateKey,
  });

  final String name;
  final String ip;
  final String port;
  final String user;
  final ServerAuthMethod authMethod;
  final String? password;
  final String? sshPrivateKey;

  Map<ServerField, ServerValidationCode> validate() {
    final errors = <ServerField, ServerValidationCode>{};
    if (name.trim().isEmpty) {
      errors[ServerField.name] = ServerValidationCode.nameRequired;
    }
    if (InternetAddress.tryParse(ip.trim()) == null) {
      errors[ServerField.ip] = ServerValidationCode.invalidIp;
    }
    final parsedPort = int.tryParse(port.trim());
    if (parsedPort == null || parsedPort < 1 || parsedPort > 65535) {
      errors[ServerField.port] = ServerValidationCode.invalidPort;
    }
    if (user.trim().isEmpty) {
      errors[ServerField.user] = ServerValidationCode.userRequired;
    }
    if (authMethod == ServerAuthMethod.password &&
        (password == null || password!.trim().isEmpty)) {
      errors[ServerField.password] = ServerValidationCode.passwordRequired;
    }
    if (authMethod == ServerAuthMethod.ssh &&
        (sshPrivateKey == null || sshPrivateKey!.trim().isEmpty)) {
      errors[ServerField.sshPrivateKey] =
          ServerValidationCode.sshPrivateKeyRequired;
    }
    return errors;
  }
}

class Server {
  const new({
    required this.id,
    required this.name,
    required this.ip,
    required this.port,
    required this.user,
    required this.authMethod,
    required this.createdAt,
    required this.updatedAt,
  });

  final int id;
  final String name;
  final String ip;
  final int port;
  final String user;
  final ServerAuthMethod authMethod;
  final DateTime createdAt;
  final DateTime updatedAt;
}
