class ServerOperatingSystemParser {
  const new();

  String? parse(String output) {
    final lines = output.split('\n');
    if (lines.first.trim() != 'FREELY_LINUX') return null;
    if (output.length > 8192) return 'Linux';
    final values = <String, String?>{};
    for (final line in lines.skip(1)) {
      final match = RegExp(r'^(PRETTY_NAME|NAME|VERSION_ID)=(.*)$')
          .firstMatch(line.trim());
      if (match != null) values[match[1]!] = _value(match[2]!);
    }
    final pretty = values['PRETTY_NAME'];
    if (pretty != null) return pretty;
    final name = values['NAME'];
    final version = values['VERSION_ID'];
    if (name == null) return 'Linux';
    return _safe(version == null ? name : '$name $version') ?? 'Linux';
  }

  String? _value(String raw) {
    var quote = '';
    var value = raw;
    if (raw.startsWith('"') || raw.startsWith("'")) {
      quote = raw[0];
      if (raw.length < 2 || !raw.endsWith(quote)) return null;
      value = raw.substring(1, raw.length - 1);
    }
    final result = StringBuffer();
    for (var index = 0; index < value.length; index++) {
      final char = value[index];
      if (char == r'\' && quote != "'") {
        if (++index == value.length) return null;
        final next = value[index];
        if (quote == '"' && ![r'$', '`', '"', r'\'].contains(next)) {
          result.write(r'\');
        }
        result.write(next);
      } else {
        if (char == quote && quote.isNotEmpty ||
            quote != "'" && (char == r'$' || char == '`') ||
            quote.isEmpty && (char == ' ' || char == '"' || char == "'")) {
          return null;
        }
        result.write(char);
      }
    }
    return _safe(result.toString());
  }

  String? _safe(String value) {
    if (value.trim().isEmpty || value.runes.length > 160) return null;
    if (value.runes.any(
      (rune) =>
          rune < 32 ||
          [0x061c, 0x200e, 0x200f, 0x2028, 0x2029].contains(rune) ||
          rune >= 127 && rune <= 159 ||
          rune >= 0x202a && rune <= 0x202e ||
          rune >= 0x2066 && rune <= 0x2069,
    )) {
      return null;
    }
    return value;
  }
}
