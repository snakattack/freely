import 'dart:convert';
import 'dart:io';

class ServerEndpoint {
  factory({required String ip, required int port}) {
    final input = ip.trim();
    final address = InternetAddress.tryParse(input);
    if (address == null || port < 1 || port > 65535) {
      throw const FormatException('Invalid server endpoint');
    }
    final bytes = address.rawAddress;
    if (bytes.length == 4) {
      return ServerEndpoint._(bytes.join('.'), port);
    }
    final groups = List<int>.generate(
      8,
      (index) => bytes[index * 2] * 256 + bytes[index * 2 + 1],
    );
    var bestStart = -1;
    var bestLength = 1;
    for (var index = 0; index < groups.length; index++) {
      if (groups[index] != 0) continue;
      final start = index;
      while (index < groups.length && groups[index] == 0) {
        index++;
      }
      if (index - start > bestLength) {
        bestStart = start;
        bestLength = index - start;
      }
    }
    final text = groups.map((group) => group.toRadixString(16)).toList();
    final normalized = bestStart < 0
        ? text.join(':')
        : '${text.take(bestStart).join(':')}::'
              '${text.skip(bestStart + bestLength).join(':')}';
    final scopeStart = input.indexOf('%');
    final scope = scopeStart < 0 ? '' : input.substring(scopeStart);
    return ServerEndpoint._('$normalized$scope', port);
  }

  const new _(this.ip, this.port);

  final String ip;
  final int port;

  bool matches(ServerEndpoint other) => other.ip == ip && other.port == port;
}

class ServerHostKey {
  factory({
    required ServerEndpoint endpoint,
    required String type,
    required String fingerprint,
  }) {
    if (!RegExp(r'^[a-zA-Z0-9@._+-]{1,80}$').hasMatch(type) ||
        !RegExp(r'^SHA256:[A-Za-z0-9+/]{43}$').hasMatch(fingerprint)) {
      throw const FormatException('Invalid SSH host key');
    }
    final digest = fingerprint.substring(7);
    final bytes = base64.decode('$digest=');
    if (bytes.length != 32 ||
        base64.encode(bytes).replaceAll('=', '') != digest) {
      throw const FormatException('Invalid SSH host key');
    }
    return ServerHostKey._(endpoint, type, fingerprint);
  }

  const new _(this.endpoint, this.type, this.fingerprint);

  final ServerEndpoint endpoint;
  final String type;
  final String fingerprint;

  bool matches(ServerHostKey other) =>
      endpoint.matches(other.endpoint) && fingerprint == other.fingerprint;
}
