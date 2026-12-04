import 'package:flutter_test/flutter_test.dart';
import 'package:freely/features/servers/data/server_operating_system_parser.dart';

void main() {
  const parser = ServerOperatingSystemParser();
  test(
    'verified Linux name follows pretty then name and version precedence',
    () {
      expect(
        parser.parse(
          'FREELY_LINUX\nPRETTY_NAME="Ubuntu 24.04 LTS"\n'
          'NAME=Ubuntu\nVERSION_ID="24.04"',
        ),
        'Ubuntu 24.04 LTS',
      );
      expect(
        parser.parse("FREELY_LINUX\nNAME='Debian GNU/Linux'\nVERSION_ID=12"),
        'Debian GNU/Linux 12',
      );
      expect(parser.parse('FREELY_LINUX\nNAME=Linux'), 'Linux');
      expect(parser.parse('FREELY_LINUX\n'), 'Linux');
      expect(parser.parse('PRETTY_NAME=Ubuntu'), isNull);
    },
  );
  test('quoted escaped and duplicate values are text not execution', () {
    expect(
      parser.parse(
        'FREELY_LINUX'
        '\n'
        r'PRETTY_NAME="Name \"quoted\" \$data"',
      ),
      r'Name "quoted" $data',
    );
    expect(
      parser.parse(
        'FREELY_LINUX\n'
        r'PRETTY_NAME="Name \q"',
      ),
      r'Name \q',
    );
    expect(parser.parse("FREELY_LINUX\nPRETTY_NAME='Name \\q'"), r'Name \q');
    expect(
      parser.parse('FREELY_LINUX\nNAME=Old\nNAME=New\nVERSION_ID=2'),
      'New 2',
    );
    expect(
      parser.parse(
        'FREELY_LINUX\nPRETTY_NAME="\$(touch /tmp/forbidden)"\nNAME=Safe',
      ),
      'Safe',
    );
    expect(
      parser.parse("FREELY_LINUX\nPRETTY_NAME='\$(touch /tmp/forbidden)'"),
      r'$(touch /tmp/forbidden)',
    );
    expect(parser.parse('FREELY_LINUX\nPASSWORD=secret-sentinel'), 'Linux');
  });
  for (final value in [
    '"unterminated',
    '"name""other"',
    '"name\u0000"',
    '"name\u001b"',
    '"name\u202e"',
    '"name\u061c"',
    '"name\u200e"',
    '"name\u200f"',
    '"name\u2028"',
    '"name\u2029"',
    '"${'x' * 161}"',
  ]) {
    test('unsafe field becomes safe fallback case ${value.length}', () {
      expect(parser.parse('FREELY_LINUX\nPRETTY_NAME=$value'), 'Linux');
    });
  }
  test('combined display length and oversized response are bounded', () {
    expect(
      parser.parse('FREELY_LINUX\nNAME=${'x' * 150}\nVERSION_ID=${'1' * 20}'),
      'Linux',
    );
    expect(parser.parse('FREELY_LINUX\n${'x' * 8192}'), 'Linux');
    expect(parser.parse('foreign\n${'x' * 8192}'), isNull);
  });
}
