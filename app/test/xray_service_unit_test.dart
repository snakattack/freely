import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:freely/features/xray/data/xray_runtime_commands.dart';

const _binary = '/usr/local/bin/xray';
const _config = '/usr/local/etc/xray';

String _unit(String execution, String runtimeDirectory) =>
    '''
[Unit]
Description=Xray Service
Documentation=https://xtls.github.io/
After=network.target nss-lookup.target
[Service]
User=xray
Group=xray
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
NoNewPrivileges=yes
UMask=0077
ExecStart=$execution
Restart=on-failure
RestartPreventExitStatus=23
LimitNPROC=10000
LimitNOFILE=1000000
RuntimeDirectory=$runtimeDirectory
RuntimeDirectoryMode=0755
[Install]
WantedBy=multi-user.target
''';

void main() {
  final bash = Platform.isWindows
      ? File('${Platform.environment['ProgramFiles']}/Git/bin/bash.exe')
      : File('/bin/bash');
  group('Xray systemd unit validation', () {
    late Directory directory;
    setUp(() async {
      directory = await Directory.systemTemp.createTemp('freely-unit-');
    });
    tearDown(() => directory.delete(recursive: true));

    Future<ProcessResult> validate(
      String unit, {
      String execution = '$_binary run -config $_config/config.json',
      String runtimeDirectory = 'xray',
    }) async {
      await File('${directory.path}/xray.service').writeAsString(unit);
      const script = XrayRuntimeCommands.common;
      final parser = script.substring(
        script.indexOf('standard_unit()'),
        script.indexOf('standard_dropins()'),
      );
      const invoke = r'standard_unit xray.service "$1" "$2"';
      return await Process.run(bash.path, [
        '-c',
        '$parser\n$invoke',
        'unit-test',
        execution,
        runtimeDirectory,
      ], workingDirectory: directory.path);
    }

    const execution = '$_binary run -config $_config/config.json';
    final official = _unit(execution, 'xray');
    test('accepts the installed service and instance template', () async {
      expect((await validate(official)).exitCode, 0);
      const instance = '$_binary run -config $_config/%i.json';
      final result = await validate(
        _unit(instance, 'xray-%i'),
        execution: instance,
        runtimeDirectory: 'xray-%i',
      );
      expect(result.exitCode, 0, reason: result.stderr.toString());
    });

    for (final (field, replacement) in [
      ('User=xray', 'User=root'),
      ('Group=xray', 'Group=other'),
      ('UMask=0077\n', ''),
      ('UMask=0077', 'UMask=0000'),
      ('NoNewPrivileges=yes', 'NoNewPrivileges=no'),
      (' CAP_NET_RAW', ' CAP_SYS_ADMIN'),
      ('ExecStart=$execution', 'ExecStart=/bin/false'),
      ('[Service]', '[Service]\nExecStartPre=/bin/false'),
      ('Group=xray', 'Group=xray\nGroup=xray'),
    ]) {
      test('rejects changed directive $field ($replacement)', () async {
        final result = await validate(official.replaceAll(field, replacement));
        expect(result.exitCode, isNot(0));
      });
    }

    test('continues to accept legacy root and nobody services', () async {
      for (final user in ['root', 'nobody']) {
        final legacy = official
            .replaceAll('https://xtls.github.io/', 'https://github.com/xtls')
            .replaceAll('User=xray', 'User=$user')
            .replaceAll('Group=xray\n', '')
            .replaceAll(' CAP_NET_RAW', '')
            .replaceAll('NoNewPrivileges=yes', 'NoNewPrivileges=true')
            .replaceAll('UMask=0077\n', '');
        expect((await validate(legacy)).exitCode, 0, reason: user);
      }
    });
  }, skip: bash.existsSync() ? false : 'Requires Bash and awk');
}
