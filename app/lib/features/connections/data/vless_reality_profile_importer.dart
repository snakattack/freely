import 'dart:convert';
import 'dart:io';

import 'package:freely/features/connections/domain/connection_profile.dart';

class ImportedConnectionProfile {
  const new({
    required this.address,
    required this.port,
    required this.name,
    required this.parameters,
  });
  final String address;
  final int port;
  final String name;
  final VlessRealityParameters parameters;
  @override
  String toString() => 'ImportedConnectionProfile';
}

class VlessRealityProfileImporter {
  const new();
  static final _controls = RegExp(r'[\x00-\x1f\x7f-\x9f]');
  static bool validName(String value) =>
      value.isNotEmpty && value.length <= 120 && !_controls.hasMatch(value);
  static bool validHostname(String value) =>
      value.isNotEmpty &&
      value.length <= 253 &&
      value
          .split('.')
          .every(
            (part) =>
                RegExp(r'^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$')
                    .hasMatch(part),
          ) &&
      !RegExp(r'^[0-9.]+$').hasMatch(value);
  static String? normalizeAddress(String value) {
    final host = value.startsWith('[') && value.endsWith(']')
        ? value.substring(1, value.length - 1)
        : value;
    final ip = InternetAddress.tryParse(host);
    if (ip != null) return ip.address;
    return validHostname(host) ? host.toLowerCase() : null;
  }

  static bool validParameters(VlessRealityParameters value) {
    if (!RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
        ).hasMatch(value.uuid) ||
        value.flow != 'xtls-rprx-vision' ||
        value.encryption != 'none' ||
        value.transport != 'tcp' ||
        value.fingerprint != 'chrome' ||
        !validHostname(value.serverName) ||
        !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(value.publicKey) ||
        !RegExp(r'^(?:[0-9a-f]{2}){0,8}$').hasMatch(value.shortId)) {
      return false;
    }
    try {
      return base64Url.decode('${value.publicKey}=').length == 32;
    } on Object {
      return false;
    }
  }

  ImportedConnectionProfile parse(String input) {
    try {
      if (input.length > 8192) {
        throw const ConnectionProfileException(
          ConnectionProfileError.invalidUri,
        );
      }
      final source = input.trim();
      if (source.isEmpty ||
          source.contains(RegExp(r'\s')) ||
          _controls.hasMatch(source) ||
          RegExp('%(?![0-9a-fA-F]{2})').hasMatch(source)) {
        throw const ConnectionProfileException(
          ConnectionProfileError.invalidUri,
        );
      }
      final uri = Uri.parse(source);
      if (uri.scheme != 'vless') {
        throw const ConnectionProfileException(
          ConnectionProfileError.unsupported,
        );
      }
      if (!source.startsWith('vless://') ||
          !uri.hasAuthority ||
          !uri.hasPort ||
          uri.path.isNotEmpty ||
          !uri.hasQuery) {
        throw const ConnectionProfileException(
          ConnectionProfileError.invalidUri,
        );
      }
      final address = normalizeAddress(uri.host);
      final uuid = Uri.decodeComponent(uri.userInfo).toLowerCase();
      if (address == null ||
          uri.port < 1 ||
          uri.port > 65535 ||
          uuid.contains(':') ||
          uuid.isEmpty) {
        throw const ConnectionProfileException(
          ConnectionProfileError.invalidUri,
        );
      }
      final query = <String, String>{};
      for (final field in uri.query.split('&')) {
        final separator = field.indexOf('=');
        if (separator < 1) {
          throw const ConnectionProfileException(
            ConnectionProfileError.invalidUri,
          );
        }
        final key = Uri.decodeComponent(field.substring(0, separator));
        final value = Uri.decodeComponent(field.substring(separator + 1));
        if (query.containsKey(key)) {
          throw const ConnectionProfileException(
            ConnectionProfileError.invalidUri,
          );
        }
        if (!{
          'encryption',
          'flow',
          'type',
          'security',
          'fp',
          'sni',
          'pbk',
          'sid',
        }.contains(key)) {
          throw const ConnectionProfileException(
            ConnectionProfileError.unsupported,
          );
        }
        query[key] = value;
      }
      if (query['security'] != 'reality' ||
          query['flow'] != 'xtls-rprx-vision' ||
          !{'tcp', 'raw'}.contains(query['type']) ||
          query['fp'] != 'chrome' ||
          (query['encryption'] ?? 'none') != 'none') {
        throw const ConnectionProfileException(
          ConnectionProfileError.unsupported,
        );
      }
      if (!query.containsKey('sid') || query['pbk'] == null) {
        throw const ConnectionProfileException(
          ConnectionProfileError.invalidUri,
        );
      }
      final parameters = VlessRealityParameters(
        uuid: uuid,
        serverName: (query['sni'] ?? address).toLowerCase(),
        publicKey: query['pbk']!,
        shortId: query['sid']!.toLowerCase(),
      );
      if (!validParameters(parameters)) {
        throw const ConnectionProfileException(
          ConnectionProfileError.invalidUri,
        );
      }
      final name = uri.hasFragment
          ? Uri.decodeComponent(uri.fragment)
          : address;
      if (!validName(name)) {
        throw const ConnectionProfileException(
          ConnectionProfileError.invalidUri,
        );
      }
      return ImportedConnectionProfile(
        address: address,
        port: uri.port,
        name: name,
        parameters: parameters,
      );
    } on ConnectionProfileException {
      rethrow;
    } on Object {
      throw const ConnectionProfileException(ConnectionProfileError.invalidUri);
    }
  }
}
