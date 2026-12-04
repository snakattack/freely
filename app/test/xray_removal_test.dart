import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:freely/core/ssh/ssh_command_executor.dart';
import 'package:freely/features/servers/domain/server_repository.dart';
import 'package:freely/features/xray/data/ssh_xray_deployment.dart';
import 'package:freely/features/xray/domain/xray_deployment.dart';

const _absent = SshCommandResult(exitCode: 0, stdout: 'FREELY_XRAY_ABSENT\n');
SshCommandResult _version(String version) =>
    SshCommandResult(exitCode: 0, stdout: 'Xray $version (synthetic)\n');

class _Executor implements SshCommandExecutor {
  new(this.responses);
  final List<Object> responses;
  final commands = <String>[];
  Uint8List? payload;
  List<int>? sentBytes;
  @override
  Future<SshCommandResult> executeCommand(
    String command, {
    required Duration timeout,
    int maxOutputBytes = 65536,
    Uint8List? stdin,
  }) async {
    commands.add(command);
    expect(timeout, lessThanOrEqualTo(const Duration(minutes: 5)));
    expect(maxOutputBytes, lessThanOrEqualTo(65536));
    if (stdin != null) {
      payload = stdin;
      sentBytes = List.of(stdin);
    }
    final response = responses.removeAt(0);
    if (response is SshCommandResult) return response;
    if (response is Exception) throw response;
    throw StateError('Invalid synthetic response');
  }
}

TypeMatcher<XrayDeploymentException> _failure(XrayDeploymentError code) =>
    isA<XrayDeploymentException>().having(
      (error) => error.code,
      'safe code',
      code,
    );

void main() {
  for (final rejection in [
    const ServerRecordChangedException(),
    const ServerStorageException(),
  ]) {
    test('postremove rejection keeps submitted mutation $rejection', () async {
      final executor = _Executor([
        _version('26.3.27'),
        const SshCommandResult(exitCode: 0),
        rejection,
      ]);
      await expectLater(
        SshXrayDeployment(executor).remove(expectedVersion: 'v26.3.27'),
        throwsA(
          _failure(
            XrayDeploymentError.commandFailed,
          ).having((error) => error.commandSubmitted, 'prior mutation', true),
        ),
      );
      expect(executor.commands.length, 3);
    });
    test(
      'initial remove read rejection has no prior mutation $rejection',
      () async {
        final executor = _Executor([rejection]);
        await expectLater(
          SshXrayDeployment(executor).remove(expectedVersion: 'v26.3.27'),
          throwsA(
            _failure(
              XrayDeploymentError.commandFailed,
            ).having((error) => error.commandSubmitted, 'no mutation', false),
          ),
        );
        expect(executor.commands.length, 1);
      },
    );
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
      'postremove failure keeps prior mutation and safe diagnostic $proof',
      () async {
        final executor = _Executor([
          _version('26.3.27'),
          const SshCommandResult(exitCode: 0),
          proof,
        ]);
        await expectLater(
          SshXrayDeployment(executor)
              .remove(expectedVersion: 'v26.3.27', sudoPassword: 'secret'),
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
    'no-remove guard followed by unknown CLI has no prior mutation',
    () async {
      final executor = _Executor([
        _version('26.3.27'),
        const SshCommandResult(exitCode: 85),
        const SshCommandResult(exitCode: 0, stdout: 'unknown'),
      ]);
      await expectLater(
        SshXrayDeployment(executor).remove(expectedVersion: 'v26.3.27'),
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

  test('absence is an idempotent read-only no-op', () async {
    final executor = _Executor([_absent, _absent]);
    final service = SshXrayDeployment(executor);
    for (var attempt = 0; attempt < 2; attempt++) {
      expect(
        (await service.remove(expectedVersion: '26.3.27')).status,
        XrayRemovalStatus.alreadyAbsent,
      );
    }
    expect(executor.commands.length, 2);
    expect(executor.commands.join(), isNot(contains('install-release.sh')));
    expect(executor.payload, isNull);
  });
  for (final version in ['26.3.27', 'v26.3.26', '26.3.27-beta.1']) {
    test(
      'confirmed actual standard $version removed and actual absence verified',
      () async {
        final executor = _Executor([
          _version(version),
          const SshCommandResult(exitCode: 0),
          _absent,
        ]);
        final result = await SshXrayDeployment(executor)
            .remove(expectedVersion: version);
        expect(result.status, XrayRemovalStatus.removed);
        expect(executor.commands.length, 3);
        final command = executor.commands[1];
        expect(
          command,
          contains(
            'https://github.com/XTLS/Xray-install/raw/main/install-release.sh',
          ),
        );
        expect(command, contains(r'"$temporary/install-release.sh" remove'));
        for (final forbidden in [
          '--purge',
          '--version',
          'api.github.com',
          '| bash',
          '--force',
          ' latest',
        ]) {
          expect(command, isNot(contains(forbidden)));
        }
        expect(r'check_removal || exit $?'.allMatches(command).length, 4);
        expect(command, contains('DAT_PATH=/usr/local/share/xray'));
        expect(command, contains('JSON_PATH=/usr/local/etc/xray'));
        expect(command, contains('JSONS_PATH='));
        expect(command, contains('/usr/bin/env -i PATH='));
        expect(command, contains('unset BASH_ENV ENV'));
        expect(executor.commands.last, SshXrayDeployment.discoveryCommand);
      },
    );
  }
  test('repeat after verified removal submits no second installer', () async {
    final executor = _Executor([
      _version('26.3.27'),
      const SshCommandResult(exitCode: 0),
      _absent,
      _absent,
    ]);
    final service = SshXrayDeployment(executor);
    expect(
      (await service.remove(expectedVersion: 'v26.3.27')).status,
      XrayRemovalStatus.removed,
    );
    expect(
      (await service.remove(expectedVersion: 'v26.3.27')).status,
      XrayRemovalStatus.alreadyAbsent,
    );
    expect(
      executor.commands
          .where((command) => command.contains('install-release.sh'))
          .length,
      1,
    );
  });
  test('version changed since confirmation blocks installer', () async {
    final executor = _Executor([_version('26.3.26')]);
    await expectLater(
      SshXrayDeployment(executor).remove(expectedVersion: 'v26.3.27'),
      throwsA(
        _failure(XrayDeploymentError.installationChanged)
            .having((error) => error.installedVersion, 'actual', 'v26.3.26'),
      ),
    );
    expect(executor.commands.length, 1);
  });
  test('custom/broken/symlink layout blocks destructive command', () async {
    final executor = _Executor([
      const SshCommandResult(exitCode: 84, stderr: 'synthetic guard'),
    ]);
    await expectLater(
      SshXrayDeployment(executor).remove(expectedVersion: 'v26.3.27'),
      throwsA(_failure(XrayDeploymentError.unsupportedInstallation)),
    );
    expect(executor.commands.length, 1);
    expect(executor.commands.single, isNot(contains('install-release.sh')));
  });
  for (final current in [
    const SshCommandResult(exitCode: 73),
    const SshCommandResult(exitCode: 0, stdout: 'unknown'),
  ]) {
    test(
      'unknown/failed CLI is not absence or permission to remove ${current.exitCode}',
      () async {
        final executor = _Executor([current]);
        await expectLater(
          SshXrayDeployment(executor).remove(expectedVersion: 'v26.3.27'),
          throwsA(isA<XrayDeploymentException>()),
        );
        expect(executor.commands.length, 1);
      },
    );
  }
  for (final entry in {
    80: XrayDeploymentError.downloadFailed,
    81: XrayDeploymentError.removalFailed,
    83: XrayDeploymentError.installationChanged,
    84: XrayDeploymentError.unsupportedInstallation,
    86: XrayDeploymentError.unknownInstallation,
    1: XrayDeploymentError.commandFailed,
  }.entries) {
    test('distinct privileged failure ${entry.key} never retries, '
        'retains safe diagnostic', () async {
      const password = '  synthetic-юникод  ';
      final executor = _Executor([
        _version('26.3.27'),
        SshCommandResult(exitCode: entry.key, stderr: 'diagnostic $password'),
      ]);
      await expectLater(
        SshXrayDeployment(executor)
            .remove(expectedVersion: 'v26.3.27', sudoPassword: password),
        throwsA(
          _failure(entry.value)
              .having(
                (error) => error.stderr,
                'diagnostics',
                'diagnostic [redacted]',
              )
              .having(
                (error) => error.toString().contains(password),
                'safe exception',
                false,
              ),
        ),
      );
      expect(executor.commands.length, 2);
      expect(executor.commands.join(), isNot(contains(password)));
      expect(executor.sentBytes, utf8.encode('$password\n'));
      expect(executor.payload!.every((byte) => byte == 0), isTrue);
    });
  }
  test(
    'installation disappearing before privileged removal is verified no-op',
    () async {
      final executor = _Executor([
        _version('26.3.27'),
        const SshCommandResult(exitCode: 85),
        _absent,
      ]);
      expect(
        (await SshXrayDeployment(executor).remove(expectedVersion: 'v26.3.27'))
            .status,
        XrayRemovalStatus.alreadyAbsent,
      );
    },
  );
  test(
    'absent guard followed by new executable is installationChanged',
    () async {
      final executor = _Executor([
        _version('26.3.27'),
        const SshCommandResult(exitCode: 85),
        _version('26.3.26'),
      ]);
      await expectLater(
        SshXrayDeployment(executor).remove(expectedVersion: 'v26.3.27'),
        throwsA(_failure(XrayDeploymentError.installationChanged)),
      );
    },
  );
  test(
    'successful installer with executable still present is failure',
    () async {
      final executor = _Executor([
        _version('26.3.27'),
        const SshCommandResult(exitCode: 0),
        _version('26.3.27'),
      ]);
      await expectLater(
        SshXrayDeployment(executor).remove(expectedVersion: 'v26.3.27'),
        throwsA(
          _failure(XrayDeploymentError.executableStillAvailable)
              .having((error) => error.commandSubmitted, 'prior mutation', true)
              .having((error) => error.installedVersion, 'actual', 'v26.3.27'),
        ),
      );
      expect(executor.commands.length, 3);
    },
  );
  for (final proof in [
    const SshCommandResult(exitCode: 73),
    const SshCommandResult(exitCode: 0, stdout: 'unknown'),
  ]) {
    test(
      'post-remove unknown/non-executable does not claim success ${proof.exitCode}',
      () async {
        final executor = _Executor([
          _version('26.3.27'),
          const SshCommandResult(exitCode: 0),
          proof,
        ]);
        await expectLater(
          SshXrayDeployment(executor).remove(expectedVersion: 'v26.3.27'),
          throwsA(isA<XrayDeploymentException>()),
        );
        expect(executor.commands.length, 3);
      },
    );
  }
  for (final error in SshCommandError.values) {
    test('unconfirmed SSH $error does not retry', () async {
      final executor = _Executor([
        _version('26.3.27'),
        SshCommandException(error, submitted: true, stderr: 'bounded'),
      ]);
      await expectLater(
        SshXrayDeployment(executor).remove(expectedVersion: 'v26.3.27'),
        throwsA(
          _failure(XrayDeploymentError.commandFailed)
              .having((error) => error.commandSubmitted, 'uncertain', true),
        ),
      );
      expect(executor.commands.length, 2);
    });
  }
  for (final expected in [
    '',
    'v26.3.27;touch /tmp/unsafe',
    '26.3.27\n',
    "26.3.27'",
    r'26.3.27$(id)',
    '26.3',
    'x' * 129,
  ]) {
    test(
      'invalid confirmed token sends no command ${expected.length}',
      () async {
        final executor = _Executor([]);
        await expectLater(
          SshXrayDeployment(executor).remove(expectedVersion: expected),
          throwsA(_failure(XrayDeploymentError.invalidExpectedVersion)),
        );
        expect(executor.commands, isEmpty);
      },
    );
  }
  for (final password in [
    'bad\nsecret',
    'bad\rsecret',
    'bad\u0000secret',
    'ю' * 2049,
  ]) {
    test('invalid sudo sends no command ${password.length}', () async {
      final executor = _Executor([]);
      await expectLater(
        SshXrayDeployment(executor)
            .remove(expectedVersion: 'v26.3.27', sudoPassword: password),
        throwsA(_failure(XrayDeploymentError.invalidSudoPassword)),
      );
      expect(executor.commands, isEmpty);
    });
  }
}
