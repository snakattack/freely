import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:freely/core/ssh/ssh_command_executor.dart';
import 'package:freely/features/servers/domain/server_sudo_password.dart';
import 'package:freely/features/xray_connections/domain/managed_connection.dart';

class VlessRealityDraft extends ConnectionDraft {
  const new({this.port, this.target, this.serverName});
  final int? port;
  final String? target;
  final String? serverName;
}

class VlessRealityConfiguration {
  const new({
    required this.port,
    required this.uuid,
    required this.privateKey,
    required this.publicKey,
    required this.shortId,
    required this.targetAddress,
    required this.serverName,
    required this.listen,
    this.targetHostname,
    this.users = const [],
  });
  final int port;
  final String uuid;
  final String privateKey;
  final String publicKey;
  final String shortId;
  final String targetAddress;
  final String serverName;
  final String listen;
  final String? targetHostname;
  final List<Map<String, String>> users;
  @override
  String toString() => 'VlessRealityConfiguration(port: $port)';
  String encode() => jsonEncode({
    'port': port,
    'uuid': uuid,
    'privateKey': privateKey,
    'publicKey': publicKey,
    'shortId': shortId,
    'targetAddress': targetAddress,
    'serverName': serverName,
    'listen': listen,
    'targetHostname': targetHostname,
    if (users.isNotEmpty) 'users': users,
  });
  String _targetHost() =>
      targetAddress.contains(':') ? '[$targetAddress]' : targetAddress;
  Map<String, Object?> inbound(String tag) => {
    'tag': tag,
    'listen': listen,
    'port': port,
    'protocol': 'vless',
    'settings': {
      'clients': [
        {'id': uuid, 'flow': 'xtls-rprx-vision'},
        for (final user in users)
          {'id': user['uuid'], 'flow': 'xtls-rprx-vision'},
      ],
      'decryption': 'none',
    },
    'streamSettings': {
      'network': 'raw',
      'security': 'reality',
      'realitySettings': {
        'show': false,
        'target':
            '${_targetHost()}'
            ':443',
        'xver': 0,
        'serverNames': [serverName],
        'privateKey': privateKey,
        'shortIds': [shortId],
      },
    },
  };
}

class VlessRealityHandler
    implements ConnectionTypeHandler, ConnectionUserHandler {
  const new();
  static const defaultTarget = 'www.microsoft.com';
  static const defaultPort = 443;
  @override
  ConnectionTypeDescriptor get descriptor => const ConnectionTypeDescriptor(
    id: 'vless-reality',
    label: 'VLESS + REALITY',
  );
  static bool validHostname(String value) =>
      value.length <= 253 &&
      value.contains('.') &&
      value
          .split('.')
          .every(
            (part) =>
                RegExp(r'^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$')
                    .hasMatch(part),
          ) &&
      InternetAddress.tryParse(value) == null;
  static bool publicAddress(String value) {
    final address = InternetAddress.tryParse(value);
    if (address == null) return false;
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      return !(bytes[0] == 0 ||
          bytes[0] == 10 ||
          bytes[0] == 127 ||
          bytes[0] >= 224 ||
          bytes[0] == 169 && bytes[1] == 254 ||
          bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31 ||
          bytes[0] == 192 &&
              (bytes[1] == 168 || bytes[1] == 0 || bytes[1] == 2) ||
          bytes[0] == 100 && bytes[1] >= 64 && bytes[1] <= 127 ||
          bytes[0] == 198 &&
              (bytes[1] == 18 || bytes[1] == 19 || bytes[1] == 51) ||
          bytes[0] == 203 && bytes[1] == 0 && bytes[2] == 113);
    }
    return bytes[0] & 0xe0 == 0x20 &&
        !(bytes[0] == 0x20 &&
            bytes[1] == 0x01 &&
            bytes[2] == 0x0d &&
            bytes[3] == 0xb8);
  }

  static const dnsCommand = r'''
LC_ALL=C; export LC_ALL
IFS= read -r target || exit 1
IFS= read -r server || exit 1
command -v getent >/dev/null || exit 72
getent ahosts "$target" | awk '{print $1}' | sort -u
printf 'FREELY_SELF\n'
getent ahosts "$server" | awk '{print $1}' | sort -u
hostname -I
''';
  static const tlsCommand = r'''
LC_ALL=C; export LC_ALL
IFS= read -r address || exit 1
IFS= read -r name || exit 1
command -v openssl >/dev/null && command -v timeout >/dev/null || exit 72
case "$address" in *:*) address="[$address]" ;; esac
timeout 15 openssl s_client -connect "$address:443" -servername "$name" -verify_hostname "$name" -verify_return_error -tls1_3 -alpn h2 </dev/null
''';
  static const listenerCommand = '''
LC_ALL=C; export LC_ALL
command -v ss >/dev/null || exit 72
ss -H -ltn
''';
  Future<SshCommandResult> _command(
    SshCommandExecutor executor,
    String command, {
    String? input,
    int limit = 32768,
  }) async {
    final bytes = input == null ? null : Uint8List.fromList(utf8.encode(input));
    try {
      final result = await executor.executeCommand(
        command,
        timeout: const Duration(seconds: 20),
        maxOutputBytes: limit,
        stdin: bytes,
      );
      if (result.exitCode == 72) {
        throw const ManagedConnectionException(
          ManagedConnectionError.targetToolUnavailable,
        );
      }
      if (result.exitCode != 0) {
        throw const ManagedConnectionException(
          ManagedConnectionError.commandFailed,
        );
      }
      return result;
    } on ManagedConnectionException {
      rethrow;
    } on Object {
      throw const ManagedConnectionException(
        ManagedConnectionError.commandFailed,
      );
    } finally {
      bytes?.fillRange(0, bytes.length, 0);
    }
  }

  static Set<String> listeners(String output, int port) {
    final found = <String>{};
    for (final line in output.split('\n')) {
      final fields = line.trim().split(RegExp(r'\s+'));
      if (fields.length < 4) continue;
      final local = fields[3];
      if (!local.endsWith(':$port')) continue;
      found.add(local.substring(0, local.length - ':$port'.length));
    }
    return found;
  }

  @override
  Future<bool> ready(
    SshCommandExecutor executor,
    PreparedConnection prepared, {
    required int mainPid,
    bool privileged = false,
    String? sudoPassword,
  }) async {
    if (mainPid < 1 ||
        sudoPassword != null &&
            (!privileged || !ServerSudoPassword.isValid(sudoPassword))) {
      throw const ManagedConnectionException(
        ManagedConnectionError.runtimeUnavailable,
      );
    }
    final config = jsonDecode(prepared.payload) as Map<String, dynamic>;
    final ipv6 = config['listen'] == '::';
    final flag = ipv6 ? '-H -ltnpe6' : '-H -ltnpe';
    final command = _listenerQuery(flag, privileged, sudoPassword);
    final result = await _command(
      executor,
      command,
      input: sudoPassword == null ? null : '$sudoPassword\n',
    );
    return _ready(result.stdout, prepared, mainPid, ipv6);
  }

  static String _listenerQuery(
    String flag,
    bool privileged,
    String? sudoPassword,
  ) {
    if (privileged) {
      final sudo = sudoPassword == null
          ? '/usr/bin/sudo -n --'
          : "/usr/bin/sudo -S -p '' --";
      return 'PATH=/usr/sbin:/usr/bin:/sbin:/bin; export PATH\n'
          'binary=\$(command -v ss) || exit 72\n'
          'if [ "\$(/usr/bin/id -u)" = 0 ]; then exec "\$binary" $flag; fi\n'
          'exec $sudo "\$binary" $flag';
    }
    return listenerCommand.replaceFirst('ss -H -ltn', 'ss $flag');
  }

  static bool _ready(
    String output,
    PreparedConnection prepared,
    int mainPid,
    bool ipv6,
  ) {
    var unavailable = false;
    for (final line in output.split('\n')) {
      final fields = line.trim().split(RegExp(r'\s+'));
      if (fields.length < 4) continue;
      final local = fields[3];
      if (!local.endsWith(':${prepared.port}')) continue;
      final address = local.substring(
        0,
        local.length - ':${prepared.port}'.length,
      );
      if (!(address == (ipv6 ? '[::]' : '0.0.0.0') ||
          address == '*' ||
          !ipv6 && address == '[::]')) {
        continue;
      }
      final pids = RegExp(r'",pid=([0-9]+),fd=[0-9]+\)')
          .allMatches(line)
          .map((m) => int.parse(m[1]!))
          .toSet();
      if (pids.isNotEmpty && !pids.contains(mainPid)) continue;
      if (!ipv6 && address != '0.0.0.0') {
        final processEnd = line.lastIndexOf('))');
        final details = processEnd < 0 ? line : line.substring(processEnd + 2);
        final modes = RegExp(r'(?:^|\s)v6only:([01])(?=\s|$)')
            .allMatches(details)
            .toList();
        if (modes.length != 1) {
          unavailable = true;
          continue;
        }
        if (modes.single[1] != '0') continue;
      }
      if (pids.contains(mainPid)) return true;
      if (pids.isEmpty) unavailable = true;
    }
    if (unavailable) {
      throw const ManagedConnectionException(
        ManagedConnectionError.runtimeUnavailable,
      );
    }
    return false;
  }

  @override
  Future<PreparedConnection> prepare(
    ConnectionDraft draft, {
    required String tag,
    required SshCommandExecutor executor,
    required String serverAddress,
    String? sudoPassword,
  }) => _prepare(
    draft,
    tag: tag,
    executor: executor,
    serverAddress: serverAddress,
    sudoPassword: sudoPassword,
  );

  @override
  ConnectionDraft editDraft(PreparedConnection previous) {
    final data = jsonDecode(previous.payload) as Map<String, dynamic>;
    return VlessRealityDraft(
      port: previous.port,
      target:
          data['targetHostname'] as String? ?? data['targetAddress'] as String,
      serverName: data['serverName'] as String,
    );
  }

  @override
  Future<PreparedConnection> prepareEdit(
    ConnectionDraft draft, {
    required PreparedConnection previous,
    required String tag,
    required SshCommandExecutor executor,
    required String serverAddress,
    required int mainPid,
    String? sudoPassword,
  }) => _prepare(
    draft,
    tag: tag,
    executor: executor,
    serverAddress: serverAddress,
    sudoPassword: sudoPassword,
    previous: previous,
    mainPid: mainPid,
  );

  Future<PreparedConnection> _prepare(
    ConnectionDraft draft, {
    required String tag,
    required SshCommandExecutor executor,
    required String serverAddress,
    String? sudoPassword,
    PreparedConnection? previous,
    int? mainPid,
  }) async {
    if (draft is! VlessRealityDraft) {
      throw const ManagedConnectionException(
        ManagedConnectionError.unsupportedType,
      );
    }
    final port = draft.port ?? defaultPort;
    if (port < 1 || port > 65535) {
      throw const ManagedConnectionException(
        ManagedConnectionError.invalidPort,
      );
    }
    final target = draft.target?.trim().toLowerCase() ?? defaultTarget;
    final name = draft.serverName?.trim().toLowerCase() ?? target;
    final old = previous == null
        ? null
        : jsonDecode(previous.payload) as Map<String, dynamic>;
    final retainedAddress =
        old != null &&
        old['targetHostname'] == null &&
        target == old['targetAddress'];
    if ((!validHostname(target) && !retainedAddress) ||
        !validHostname(name) ||
        serverAddress.contains(RegExp(r'[\r\n\x00]'))) {
      throw const ManagedConnectionException(
        ManagedConnectionError.invalidTarget,
      );
    }
    final sockets = await _command(executor, listenerCommand);
    if (listeners(sockets.stdout, port).isNotEmpty) {
      if (previous == null || previous.port != port || mainPid == null) {
        throw const ManagedConnectionException(ManagedConnectionError.portBusy);
      }
      final evidence = await _command(
        executor,
        _listenerQuery('-H -ltnpe', true, sudoPassword),
        input: sudoPassword == null ? null : '$sudoPassword\n',
      );
      if (!_ready(evidence.stdout, previous, mainPid, old!['listen'] == '::')) {
        throw const ManagedConnectionException(ManagedConnectionError.portBusy);
      }
      for (final line in evidence.stdout.split('\n')) {
        final fields = line.trim().split(RegExp(r'\s+'));
        if (fields.length < 4 || !fields[3].endsWith(':$port')) continue;
        final pids = RegExp(r'",pid=([0-9]+),fd=[0-9]+\)')
            .allMatches(line)
            .map((m) => int.parse(m[1]!))
            .toSet();
        if (pids.length != 1 || !pids.contains(mainPid)) {
          throw const ManagedConnectionException(
            ManagedConnectionError.portBusy,
          );
        }
      }
    }
    final dns = await _command(
      executor,
      dnsCommand,
      input: '${retainedAddress ? serverAddress : target}\n$serverAddress\n',
    );
    final segments = dns.stdout.split('FREELY_SELF\n');
    if (segments.length != 2) {
      throw const ManagedConnectionException(
        ManagedConnectionError.targetUnavailable,
      );
    }
    final resolved = segments.first
        .split(RegExp(r'\s+'))
        .where((v) => v.isNotEmpty)
        .toSet();
    final self = segments.last
        .split(RegExp(r'\s+'))
        .where((v) => v.isNotEmpty)
        .toSet();
    final addresses = retainedAddress ? {target} : resolved;
    if (addresses.isEmpty ||
        addresses.any((v) => !publicAddress(v) || self.contains(v))) {
      throw const ManagedConnectionException(
        ManagedConnectionError.invalidTarget,
      );
    }
    final address =
        old != null && (retainedAddress || old['targetHostname'] == target)
        ? old['targetAddress'] as String
        : addresses.first;
    if (!publicAddress(address) || self.contains(address)) {
      throw const ManagedConnectionException(
        ManagedConnectionError.invalidTarget,
      );
    }
    final tls = await _command(
      executor,
      tlsCommand,
      input: '$address\n$name\n',
    );
    final output = '${tls.stdout}\n${tls.stderr}';
    if (!RegExp(r'(?:Protocol\s*:\s*TLSv1\.3|New, TLSv1\.3)')
            .hasMatch(output) ||
        RegExp(
              r'^ALPN protocol:.*$',
              multiLine: true,
            ).allMatches(output).length !=
            1 ||
        !RegExp(r'^ALPN protocol: h2\r?$', multiLine: true).hasMatch(output) ||
        output.contains('No ALPN negotiated') ||
        !RegExp(
          r'^\s*Verify return code: 0 \(ok\)\r?$',
          multiLine: true,
        ).hasMatch(output)) {
      throw const ManagedConnectionException(
        ManagedConnectionError.targetUnavailable,
      );
    }
    String privateKey;
    String publicKey;
    String uuid;
    String shortId;
    if (old != null) {
      privateKey = old['privateKey'] as String;
      publicKey = old['publicKey'] as String;
      uuid = old['uuid'] as String;
      shortId = old['shortId'] as String;
    } else {
      final keys = await _command(
        executor,
        '/usr/local/bin/xray x25519',
        limit: 4096,
      );
      final generatedPrivateKey = RegExp(
        r'^PrivateKey: ([A-Za-z0-9_-]{43})$',
        multiLine: true,
      ).firstMatch(keys.stdout)?.group(1);
      final generatedPublicKey = RegExp(
        r'^Password \(PublicKey\): ([A-Za-z0-9_-]{43})$',
        multiLine: true,
      ).firstMatch(keys.stdout)?.group(1);
      if (generatedPrivateKey == null || generatedPublicKey == null) {
        throw const ManagedConnectionException(
          ManagedConnectionError.invalidKeys,
        );
      }
      privateKey = generatedPrivateKey;
      publicKey = generatedPublicKey;
      final random = Random.secure();
      final bytes = List<int>.generate(16, (_) => random.nextInt(256));
      bytes[6] = bytes[6] & 15 | 64;
      bytes[8] = bytes[8] & 63 | 128;
      final hex = bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
      uuid =
          '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
          '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
          '${hex.substring(20)}';
      shortId = List<int>.generate(
        8,
        (_) => random.nextInt(256),
      ).map((v) => v.toRadixString(16).padLeft(2, '0')).join();
    }
    final config = VlessRealityConfiguration(
      port: port,
      users: _users(previous?.payloadVersion == 3 ? old : null),
      uuid: uuid,
      privateKey: privateKey,
      publicKey: publicKey,
      shortId: shortId,
      targetAddress: address,
      targetHostname: retainedAddress ? null : target,
      serverName: name,
      listen:
          old?['listen'] as String? ??
          (InternetAddress.tryParse(serverAddress)?.type ==
                  InternetAddressType.IPv6
              ? '::'
              : '0.0.0.0'),
    );
    return PreparedConnection(
      port: port,
      payloadVersion: previous?.payloadVersion == 3 ? 3 : 2,
      payload: previous?.payloadVersion == 3
          ? jsonEncode({
              ...jsonDecode(config.encode()) as Map<String, dynamic>,
              'users': config.users,
            })
          : config.encode(),
      inbound: config.inbound(tag),
    );
  }

  static final _uuidPattern = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  );
  static bool _validName(String name) =>
      name.isNotEmpty &&
      name == name.trim() &&
      name.length <= 120 &&
      !name.contains(RegExp(r'[\x00-\x1f\x7f-\x9f]'));
  static List<Map<String, String>> _users(
    Map<String, dynamic>? data, {
    bool required = false,
  }) {
    if (data == null || !data.containsKey('users')) {
      if (required) {
        throw const ManagedConnectionException(
          ManagedConnectionError.unsupportedPayload,
        );
      }
      return const [];
    }
    return (data['users'] as List)
        .map((value) {
          final user = value as Map<String, dynamic>;
          return {
            'id': user['id'] as String,
            'name': user['name'] as String,
            'uuid': user['uuid'] as String,
          };
        })
        .toList(growable: false);
  }

  static bool _validUsers(List<Map<String, String>> users, String legacyUuid) {
    final ids = <String>{};
    final names = <String>{};
    final uuids = <String>{legacyUuid};
    return users.every(
      (user) =>
          RegExp(r'^[0-9a-f]{32}$').hasMatch(user['id']!) &&
          _validName(user['name']!) &&
          _uuidPattern.hasMatch(user['uuid']!) &&
          ids.add(user['id']!) &&
          names.add(user['name']!) &&
          uuids.add(user['uuid']!),
    );
  }

  static String _uuid() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = bytes[6] & 15 | 64;
    bytes[8] = bytes[8] & 63 | 128;
    final hex = bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }

  @override
  List<ManagedConnectionUser> users(PreparedConnection previous) =>
      _users(
            previous.payloadVersion == 3
                ? jsonDecode(previous.payload) as Map<String, dynamic>
                : null,
          )
          .map((u) => ManagedConnectionUser(id: u['id']!, name: u['name']!))
          .toList(growable: false);
  @override
  PreparedConnection addUser(
    PreparedConnection previous, {
    required String tag,
    required String id,
    required String name,
  }) {
    final data = jsonDecode(previous.payload) as Map<String, dynamic>;
    final existing = previous.payloadVersion == 3
        ? _users(data, required: true)
        : <Map<String, String>>[];
    if (name.contains(RegExp(r'[\x00-\x1f\x7f-\x9f]')) ||
        !_validName(name.trim()) ||
        existing.any((u) => u['name'] == name.trim())) {
      throw const ManagedConnectionException(
        ManagedConnectionError.invalidName,
      );
    }
    data['users'] = [
      ...existing,
      {'id': id, 'name': name.trim(), 'uuid': _uuid()},
    ];
    return decode(3, jsonEncode(data), tag: tag);
  }

  @override
  PreparedConnection deleteUser(
    PreparedConnection previous, {
    required String tag,
    required String userId,
  }) {
    final data = jsonDecode(previous.payload) as Map<String, dynamic>;
    final existing = previous.payloadVersion == 3
        ? _users(data, required: true)
        : <Map<String, String>>[];
    if (!existing.any((u) => u['id'] == userId)) {
      throw const ManagedConnectionException(ManagedConnectionError.conflict);
    }
    data['users'] = existing
        .where((u) => u['id'] != userId)
        .toList(growable: false);
    return decode(3, jsonEncode(data), tag: tag);
  }

  @override
  String exportUser(
    PreparedConnection previous, {
    required String userId,
    required String serverAddress,
  }) {
    final data = jsonDecode(previous.payload) as Map<String, dynamic>;
    final user =
        (previous.payloadVersion == 3
                ? _users(data, required: true)
                : <Map<String, String>>[])
            .where((u) => u['id'] == userId)
            .firstOrNull;
    if (user == null ||
        serverAddress.isEmpty ||
        serverAddress.contains(RegExp(r'[\s/@?#\x00]'))) {
      throw const ManagedConnectionException(ManagedConnectionError.conflict);
    }
    return Uri(
      scheme: 'vless',
      userInfo: user['uuid'],
      host: serverAddress,
      port: previous.port,
      queryParameters: {
        'encryption': 'none',
        'flow': 'xtls-rprx-vision',
        'type': 'tcp',
        'security': 'reality',
        'fp': 'chrome',
        'sni': data['serverName'] as String,
        'pbk': data['publicKey'] as String,
        'sid': data['shortId'] as String,
      },
      fragment: Uri.encodeComponent(user['name']!),
    ).toString();
  }

  @override
  PreparedConnection decode(
    int version,
    String payload, {
    required String tag,
  }) {
    if (version != 1 && version != 2 && version != 3) {
      throw const ManagedConnectionException(
        ManagedConnectionError.unsupportedPayload,
      );
    }
    try {
      final data = jsonDecode(payload) as Map<String, dynamic>;
      final config = VlessRealityConfiguration(
        port: data['port'] as int,
        uuid: data['uuid'] as String,
        privateKey: data['privateKey'] as String,
        publicKey: data['publicKey'] as String,
        shortId: data['shortId'] as String,
        targetAddress: data['targetAddress'] as String,
        serverName: data['serverName'] as String,
        listen: data['listen'] as String,
        targetHostname: version >= 2 ? data['targetHostname'] as String? : null,
        users: version == 3 ? _users(data, required: true) : const [],
      );
      if (config.targetHostname != null &&
              !validHostname(config.targetHostname!) ||
          config.port < 1 ||
          config.port > 65535 ||
          !publicAddress(config.targetAddress) ||
          !validHostname(config.serverName) ||
          !{'0.0.0.0', '::'}.contains(config.listen) ||
          !RegExp(
            '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-'
            '[89ab][0-9a-f]{3}-[0-9a-f]{12}'
            r'$',
          ).hasMatch(config.uuid) ||
          !_validUsers(config.users, config.uuid) ||
          !RegExp(r'^[0-9a-f]{16}$').hasMatch(config.shortId) ||
          !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(config.privateKey) ||
          !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(config.publicKey)) {
        throw const ManagedConnectionException(
          ManagedConnectionError.unsupportedPayload,
        );
      }
      return PreparedConnection(
        port: config.port,
        payloadVersion: version,
        payload: payload,
        inbound: config.inbound(tag),
      );
    } on Object {
      throw const ManagedConnectionException(
        ManagedConnectionError.unsupportedPayload,
      );
    }
  }
}
