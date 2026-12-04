import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:freely/core/ssh/ssh_command_executor.dart';
import 'package:freely/features/servers/domain/server_repository.dart';
import 'package:freely/features/xray/data/ssh_xray_deployment.dart';
import 'package:freely/features/xray/domain/xray_deployment.dart';

const _absent = SshCommandResult(exitCode: 0, stdout: 'FREELY_XRAY_ABSENT\n');
SshCommandResult _version(String version) => SshCommandResult(
  exitCode: 0,
  stdout: 'Xray $version (Xray, Penetrates Everything.)\n',
);

class _Executor implements SshCommandExecutor {
  new(this.responses);
  final List<Object> responses;
  final commands = <String>[];
  Uint8List? payload;
  List<int>? bytes;
  @override
  Future<SshCommandResult> executeCommand(
    String command, {
    required Duration timeout,
    int maxOutputBytes = 65536,
    Uint8List? stdin,
  }) async {
    commands.add(command);
    if (stdin != null) {
      payload = stdin;
      bytes = List.of(stdin);
    }
    final response = responses.removeAt(0);
    if (response is SshCommandResult) return response;
    throw response as Exception;
  }
}

TypeMatcher<XrayDeploymentException> _failure(XrayDeploymentError code) =>
    isA<XrayDeploymentException>().having((error) => error.code, 'code', code);

void main() {
  for (final rejection in [
    const ServerRecordChangedException(),
    const ServerStorageException(),
  ]) {
    test('postinstall rejection keeps submitted mutation $rejection', () async {
      final executor = _Executor([
        _absent,
        const SshCommandResult(exitCode: 0),
        rejection,
      ]);
      await expectLater(
        SshXrayDeployment(executor).deploy(),
        throwsA(
          _failure(
            XrayDeploymentError.commandFailed,
          ).having((error) => error.commandSubmitted, 'prior mutation', true),
        ),
      );
      expect(executor.commands.length, 3);
    });
    test('initial read rejection has no prior mutation $rejection', () async {
      final executor = _Executor([rejection]);
      await expectLater(
        SshXrayDeployment(executor).deploy(),
        throwsA(
          _failure(XrayDeploymentError.commandFailed)
              .having((error) => error.commandSubmitted, 'no mutation', false),
        ),
      );
      expect(executor.commands.length, 1);
    });
  }
  for (final proof in [
    const SshCommandException(
      SshCommandError.unavailable,
      stderr: 'synthetic secret',
    ),
    const SshCommandResult(
      exitCode: 0,
      stdout: 'unknown',
      stderr: 'synthetic secret',
    ),
  ]) {
    test(
      'postinstall failure keeps prior mutation and safe diagnostic $proof',
      () async {
        final executor = _Executor([
          _absent,
          const SshCommandResult(exitCode: 0),
          proof,
        ]);
        await expectLater(
          SshXrayDeployment(executor).deploy(sudoPassword: 'secret'),
          throwsA(
            isA<XrayDeploymentException>()
                .having(
                  (error) => error.commandSubmitted,
                  'prior mutation',
                  true,
                )
                .having(
                  (error) => error.stderr,
                  'redacted',
                  'synthetic [redacted]',
                )
                .having(
                  (error) => error.toString().contains('secret'),
                  'safe',
                  false,
                ),
          ),
        );
        expect(executor.commands.length, 3);
      },
    );
  }
  test(
    'no-installer guard followed by unknown CLI has no prior mutation',
    () async {
      final executor = _Executor([
        _absent,
        const SshCommandResult(exitCode: 82),
        const SshCommandResult(exitCode: 0, stdout: 'unknown'),
      ]);
      await expectLater(
        SshXrayDeployment(executor).deploy(),
        throwsA(
          _failure(XrayDeploymentError.unknownInstallation).having(
            (error) => error.commandSubmitted,
            'no prior mutation',
            false,
          ),
        ),
      );
      expect(executor.commands.length, 3);
    },
  );
  test('initial read preserves SSH submission metadata', () async {
    final executor = _Executor([
      const SshCommandException(SshCommandError.unconfirmed, submitted: true),
    ]);
    await expectLater(
      SshXrayDeployment(executor).inspect(),
      throwsA(
        _failure(
          XrayDeploymentError.commandFailed,
        ).having((error) => error.commandSubmitted, 'original submitted', true),
      ),
    );
    expect(executor.commands.length, 1);
  });

  for (final version in ['26.3.27', 'v26.3.26', '26.3.27-beta.1']) {
    test('public inspect reports actual $version read-only', () async {
      final executor = _Executor([_version(version)]);
      expect(
        await SshXrayDeployment(executor).inspect(),
        version.startsWith('v') ? version : 'v$version',
      );
      expect(executor.commands, [SshXrayDeployment.discoveryCommand]);
      expect(executor.payload, isNull);
    });
  }
  test('public inspect only confirmed absent is null', () async {
    final executor = _Executor([_absent]);
    expect(await SshXrayDeployment(executor).inspect(), isNull);
    expect(executor.commands, [SshXrayDeployment.discoveryCommand]);
  });
  for (final response in [
    const SshCommandResult(exitCode: 73),
    const SshCommandResult(exitCode: 0, stdout: 'unknown'),
    const SshCommandException(SshCommandError.unconfirmed),
  ]) {
    test('public inspect failure never becomes absence $response', () async {
      final executor = _Executor([response]);
      await expectLater(
        SshXrayDeployment(executor).inspect(),
        throwsA(isA<XrayDeploymentException>()),
      );
      expect(executor.commands.length, 1);
    });
  }

  test('absent installs pinned version then verifies; '
      'repeat is no-op', () async {
    final executor = _Executor([
      _absent,
      const SshCommandResult(exitCode: 0),
      _version('26.3.27'),
      _version('26.3.27'),
    ]);
    final service = SshXrayDeployment(executor);
    expect((await service.deploy()).status, XrayDeploymentStatus.installed);
    expect(
      (await service.deploy()).status,
      XrayDeploymentStatus.alreadyInstalled,
    );
    expect(executor.commands, [
      SshXrayDeployment.discoveryCommand,
      SshXrayDeployment.installationCommand,
      SshXrayDeployment.discoveryCommand,
      SshXrayDeployment.discoveryCommand,
    ]);
    expect(executor.commands[1], contains('install --version v26.3.27'));
    expect(
      executor.commands[1],
      contains(
        'https://github.com/XTLS/Xray-install/raw/main/install-release.sh',
      ),
    );
    final preparation = executor.commands[1].indexOf(
      'if ! command -v unzip >/dev/null 2>&1 && '
      '[ -x /usr/bin/apt ] && [ -x /usr/bin/apt-get ]; then',
    );
    final refresh = executor.commands[1].indexOf(
      '/usr/bin/timeout --kill-after=5 60 /usr/bin/apt-get '
      '-o APT::Update::Error-Mode=any -o Acquire::Retries=0 update || exit 81',
    );
    final installing = executor.commands[1].indexOf(
      'install --version v26.3.27',
    );
    expect(preparation, greaterThan(0));
    expect(refresh, greaterThan(preparation));
    expect(installing, greaterThan(refresh));
    for (final forbidden in [
      '--force',
      'api.github.com',
      '| bash',
      '--reinstall',
      'apt-get upgrade',
      'apt-get full-upgrade',
    ]) {
      expect(executor.commands[1], isNot(contains(forbidden)));
    }
    expect('present && exit 82'.allMatches(executor.commands[1]).length, 6);
  });
  for (final version in [
    '26.3.27',
    'v26.3.27',
    '26.3.26',
    '26.3.27-beta.1',
    '26.3.270',
  ]) {
    test('existing $version is preserved', () async {
      final executor = _Executor([_version(version)]);
      final result = await SshXrayDeployment(executor).deploy();
      expect(
        result.status,
        version == '26.3.27' || version == 'v26.3.27'
            ? XrayDeploymentStatus.alreadyInstalled
            : XrayDeploymentStatus.versionMismatch,
      );
      expect(result.requiredVersion, supportedXrayVersion);
      expect(
        result.installedVersion,
        version.startsWith('v') ? version : 'v$version',
      );
      expect(executor.commands.length, 1);
    });
  }
  for (final appeared in ['26.3.27', '26.3.26']) {
    test('newly appearing installation is preserved $appeared', () async {
      final executor = _Executor([
        _absent,
        const SshCommandResult(exitCode: 82),
        _version(appeared),
      ]);
      final result = await SshXrayDeployment(executor).deploy();
      expect(
        result.status,
        appeared == '26.3.27'
            ? XrayDeploymentStatus.alreadyInstalled
            : XrayDeploymentStatus.versionMismatch,
      );
    });
  }
  for (final entry in {
    80: XrayDeploymentError.downloadFailed,
    81: XrayDeploymentError.installerFailed,
    1: XrayDeploymentError.commandFailed,
  }.entries) {
    test(
      'distinct failure ${entry.key} with safe diagnostics and stdin',
      () async {
        const secret = 'synthetic secret';
        final executor = _Executor([
          _absent,
          SshCommandResult(exitCode: entry.key, stderr: 'diagnostic $secret'),
        ]);
        await expectLater(
          SshXrayDeployment(executor).deploy(sudoPassword: secret),
          throwsA(
            _failure(entry.value)
                .having(
                  (error) => error.stderr,
                  'redacted',
                  'diagnostic [redacted]',
                )
                .having(
                  (error) => error.toString().contains(secret),
                  'safe exception',
                  false,
                ),
          ),
        );
        expect(executor.commands.length, 2);
        expect(executor.commands.join(), isNot(contains(secret)));
        expect(executor.bytes, [...secret.codeUnits, 10]);
        expect(executor.payload!.every((byte) => byte == 0), isTrue);
      },
    );
  }
  for (final output in [
    '',
    'unrecognized',
    'Xray 26.3.27weird',
    'Xray v26.3.27/other',
  ]) {
    test('unknown CLI is not absent: $output', () async {
      final executor = _Executor([
        SshCommandResult(exitCode: 0, stdout: output),
      ]);
      await expectLater(
        SshXrayDeployment(executor).deploy(),
        throwsA(_failure(XrayDeploymentError.unknownInstallation)),
      );
      expect(executor.commands.length, 1);
    });
  }
  for (final status in [1, 73, 127]) {
    test('failed/non-executable CLI $status is not absence', () async {
      final executor = _Executor([
        SshCommandResult(exitCode: status, stderr: 'retained'),
      ]);
      await expectLater(
        SshXrayDeployment(executor).deploy(),
        throwsA(
          _failure(XrayDeploymentError.commandFailed)
              .having((error) => error.stderr, 'stderr', 'retained'),
        ),
      );
      expect(executor.commands.length, 1);
    });
  }
  test('successful installer but missing executable fails', () async {
    final executor = _Executor([
      _absent,
      const SshCommandResult(exitCode: 0),
      _absent,
    ]);
    await expectLater(
      SshXrayDeployment(executor).deploy(),
      throwsA(_failure(XrayDeploymentError.executableUnavailable)),
    );
  });
  test(
    'successful installer with non-executable file fails availability',
    () async {
      final executor = _Executor([
        _absent,
        const SshCommandResult(exitCode: 0),
        const SshCommandResult(exitCode: 73),
      ]);
      await expectLater(
        SshXrayDeployment(executor).deploy(),
        throwsA(_failure(XrayDeploymentError.executableUnavailable)),
      );
    },
  );
  test('successful installer but wrong version fails without retry', () async {
    final executor = _Executor([
      _absent,
      const SshCommandResult(exitCode: 0),
      _version('26.3.26'),
    ]);
    await expectLater(
      SshXrayDeployment(executor).deploy(),
      throwsA(
        _failure(XrayDeploymentError.installedVersionMismatch)
            .having((error) => error.installedVersion, 'actual', 'v26.3.26'),
      ),
    );
    expect(executor.commands.length, 3);
  });
  test('postinstaller unknown CLI is not a verified success', () async {
    final executor = _Executor([
      _absent,
      const SshCommandResult(exitCode: 0),
      const SshCommandResult(exitCode: 0, stdout: 'unknown'),
    ]);
    await expectLater(
      SshXrayDeployment(executor).deploy(),
      throwsA(_failure(XrayDeploymentError.unknownInstallation)),
    );
    expect(executor.commands.length, 3);
  });
  for (final error in SshCommandError.values) {
    test('command $error stops without retry', () async {
      final executor = _Executor([
        _absent,
        SshCommandException(
          error,
          stderr: 'bounded synthetic',
          submitted: true,
        ),
      ]);
      await expectLater(
        SshXrayDeployment(executor).deploy(),
        throwsA(
          _failure(XrayDeploymentError.commandFailed)
              .having((error) => error.commandSubmitted, 'submitted', true),
        ),
      );
      expect(executor.commands.length, 2);
    });
  }
  for (final password in [
    'bad\npassword',
    'bad\rpassword',
    'bad\u0000password',
    'x' * 4097,
    'ю' * 2049,
  ]) {
    test('invalid password zero commands ${password.length}', () async {
      final executor = _Executor([]);
      await expectLater(
        SshXrayDeployment(executor).deploy(sudoPassword: password),
        throwsA(_failure(XrayDeploymentError.invalidSudoPassword)),
      );
      expect(executor.commands, isEmpty);
    });
  }
}
