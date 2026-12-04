import 'dart:convert';

import 'package:freely/features/xray/domain/xray_runtime.dart';

class XrayConfigDocument {
  const new _();

  static const maxBytes = 46080;

  static Map<String, Object?> parse(String source) {
    if (utf8.encode(source).length > maxBytes) _invalid();
    try {
      final parser = _Parser(source);
      final result = parser.value(0);
      parser.space();
      if (parser.offset != source.length || result is! Map<String, Object?>) {
        _invalid();
      }
      return result;
    } on XrayRuntimeException {
      rethrow;
    } on Object {
      _invalid();
    }
  }

  static Never _invalid() =>
      throw const XrayRuntimeException(XrayRuntimeError.invalidConfiguration);

  static XrayRuntimeCandidate merge(
    XrayRuntimeSnapshot snapshot,
    XrayInboundArtifact artifact,
  ) {
    if (!RegExp(r'^freely-[A-Za-z0-9-]{1,80}$').hasMatch(artifact.tag) ||
        artifact.inbound['tag'] != artifact.tag) {
      _invalid();
    }
    final document = parse(jsonEncode(snapshot.config));
    final inbound = parse(jsonEncode(artifact.inbound));
    final existing = document['inbounds'];
    if (existing != null && existing is! List<Object?>) _invalid();
    final inbounds = existing as List<Object?>? ?? <Object?>[];
    final tags = <String>{};
    Map<String, Object?>? owned;
    for (final item in inbounds) {
      if (item is! Map<String, Object?>) _invalid();
      final tag = item['tag'];
      if (tag != null && tag is! String) _invalid();
      if (tag is String && !tags.add(tag)) _invalid();
      if (tag == artifact.tag) owned = item;
    }
    if (owned != null) {
      if (!_equal(owned, inbound)) {
        throw const XrayRuntimeException(
          XrayRuntimeError.configurationConflict,
        );
      }
      return XrayRuntimeCandidate(
        json: jsonEncode(document),
        ownedTag: artifact.tag,
        alreadyPresent: true,
      );
    }
    if (document.isEmpty) {
      document['outbounds'] = <Object?>[
        <String, Object?>{'protocol': 'freedom'},
      ];
    }
    document['inbounds'] = <Object?>[...inbounds, inbound];
    final encoded = jsonEncode(document);
    parse(encoded);
    return XrayRuntimeCandidate(
      json: encoded,
      ownedTag: artifact.tag,
      alreadyPresent: false,
    );
  }

  static XrayRuntimeCandidate replace(
    XrayRuntimeSnapshot snapshot, {
    required XrayInboundArtifact expected,
    required XrayInboundArtifact replacement,
  }) {
    final previous = _artifact(expected);
    if (replacement.tag != expected.tag) _conflict();
    final desired = _artifact(replacement);
    final document = parse(jsonEncode(snapshot.config));
    final index = _ownedIndex(document, expected.tag);
    if (index < 0) _conflict();
    final inbounds = document['inbounds']! as List<Object?>;
    if (_equal(inbounds[index], desired)) {
      return _candidate(document, expected.tag, unchanged: true);
    }
    if (!_equal(inbounds[index], previous)) _conflict();
    if (!snapshot.active) {
      throw const XrayRuntimeException(XrayRuntimeError.applyFailed);
    }
    inbounds[index] = desired;
    return _candidate(document, expected.tag, unchanged: false);
  }

  static XrayRuntimeCandidate remove(
    XrayRuntimeSnapshot snapshot, {
    required XrayInboundArtifact expected,
  }) {
    final previous = _artifact(expected);
    final document = parse(jsonEncode(snapshot.config));
    final index = _ownedIndex(document, expected.tag);
    if (index < 0) {
      return _candidate(document, expected.tag, unchanged: true);
    }
    final inbounds = document['inbounds']! as List<Object?>;
    if (!_equal(inbounds[index], previous)) _conflict();
    if (!snapshot.active) {
      throw const XrayRuntimeException(XrayRuntimeError.applyFailed);
    }
    inbounds.removeAt(index);
    return _candidate(document, expected.tag, unchanged: false);
  }

  static Map<String, Object?> _artifact(XrayInboundArtifact artifact) {
    if (!RegExp(r'^freely-[A-Za-z0-9-]{1,80}$').hasMatch(artifact.tag) ||
        artifact.inbound['tag'] != artifact.tag) {
      _invalid();
    }
    return parse(jsonEncode(artifact.inbound));
  }

  static int _ownedIndex(Map<String, Object?> document, String ownedTag) {
    final existing = document['inbounds'];
    if (existing == null) return -1;
    if (existing is! List<Object?>) _invalid();
    final tags = <String>{};
    var owned = -1;
    for (var index = 0; index < existing.length; index++) {
      final item = existing[index];
      if (item is! Map<String, Object?>) _invalid();
      final tag = item['tag'];
      if (tag != null && tag is! String) _invalid();
      if (tag is String && !tags.add(tag)) _conflict();
      if (tag == ownedTag) owned = index;
    }
    return owned;
  }

  static XrayRuntimeCandidate _candidate(
    Map<String, Object?> document,
    String tag, {
    required bool unchanged,
  }) {
    final encoded = jsonEncode(document);
    parse(encoded);
    return XrayRuntimeCandidate(
      json: encoded,
      ownedTag: tag,
      alreadyPresent: unchanged,
    );
  }

  static Never _conflict() =>
      throw const XrayRuntimeException(XrayRuntimeError.configurationConflict);

  static bool _equal(Object? left, Object? right) {
    if (left is Map<String, Object?> && right is Map<String, Object?>) {
      return left.length == right.length &&
          left.keys.every(
            (key) => right.containsKey(key) && _equal(left[key], right[key]),
          );
    }
    if (left is List<Object?> && right is List<Object?>) {
      return left.length == right.length &&
          List.generate(
            left.length,
            (index) => _equal(left[index], right[index]),
          ).every((same) => same);
    }
    return left == right;
  }
}

class _Parser {
  new(this.source);
  final String source;
  int offset = 0;

  void space() {
    while (offset < source.length && ' \n\r\t'.contains(source[offset])) {
      offset++;
    }
  }

  Object? value(int depth) {
    if (depth > 64) XrayConfigDocument._invalid();
    space();
    if (offset >= source.length) XrayConfigDocument._invalid();
    final character = source[offset];
    if (character == '{') {
      offset++;
      final map = <String, Object?>{};
      space();
      if (_consume('}')) return map;
      while (true) {
        space();
        final key = _string();
        if (map.containsKey(key)) XrayConfigDocument._invalid();
        space();
        if (!_consume(':')) XrayConfigDocument._invalid();
        map[key] = value(depth + 1);
        space();
        if (_consume('}')) return map;
        if (!_consume(',')) XrayConfigDocument._invalid();
      }
    }
    if (character == '[') {
      offset++;
      final list = <Object?>[];
      space();
      if (_consume(']')) return list;
      while (true) {
        list.add(value(depth + 1));
        space();
        if (_consume(']')) return list;
        if (!_consume(',')) XrayConfigDocument._invalid();
      }
    }
    if (character == '"') return _string();
    final start = offset;
    while (offset < source.length && !' \n\r\t,]}'.contains(source[offset])) {
      offset++;
    }
    final literal = source.substring(start, offset);
    final decoded = jsonDecode(literal);
    if (decoded is num) {
      if (!decoded.isFinite ||
          decoded.abs() > 9007199254740991 ||
          _decimal(literal) != _decimal(jsonEncode(decoded))) {
        XrayConfigDocument._invalid();
      }
    } else if (decoded != null && decoded is! bool) {
      XrayConfigDocument._invalid();
    }
    return decoded;
  }

  String _string() {
    if (!_consume('"')) XrayConfigDocument._invalid();
    final start = offset - 1;
    while (offset < source.length) {
      if (source[offset] == r'\') {
        offset += 2;
      } else if (source[offset++] == '"') {
        return jsonDecode(source.substring(start, offset)) as String;
      }
    }
    XrayConfigDocument._invalid();
  }

  bool _consume(String expected) {
    if (offset >= source.length || source[offset] != expected) return false;
    offset++;
    return true;
  }

  String _decimal(String value) {
    final parts = value.toLowerCase().split('e');
    final mantissa = parts[0].split('.');
    var exponent =
        (parts.length == 2 ? int.parse(parts[1]) : 0) -
        (mantissa.length == 2 ? mantissa[1].length : 0);
    var digits = BigInt.parse(mantissa.join()).toString();
    if (digits == '0') return '0';
    while (digits.endsWith('0')) {
      digits = digits.substring(0, digits.length - 1);
      exponent++;
    }
    return '$digits:$exponent';
  }
}
