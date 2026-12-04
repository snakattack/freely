import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:freely/core/ssh/ssh_command_executor.dart';
import 'package:freely/features/xray/data/ssh_xray_runtime.dart';
import 'package:freely/features/xray/data/xray_config_document.dart';
import 'package:freely/features/xray/data/xray_runtime_commands.dart';
import 'package:freely/features/xray/domain/xray_runtime.dart';

final String _digest = 'a' * 64;
final String _identity = 'b' * 64;
final String _newDigest = 'c' * 64;

XrayRuntimeSnapshot _snapshot({
  Map<String, Object?> config = const {},
  int pid = 12,
  bool active = true,
  String? digest,
}) => XrayRuntimeSnapshot(
  config: config,
  digest: digest ?? _digest,
  serviceIdentity: _identity,
  active: active,
  mainPid: pid,
);

SshCommandResult _response({
  String? digest,
  int pid = 13,
  String config = '{}',
  String? receipt,
}) => SshCommandResult(
  exitCode: 0,
  stdout:
      '${receipt == null ? '' : 'FREELY_RECEIPT\n$receipt\n'}'
      'FREELY_RUNTIME\n${digest ?? _newDigest}\n'
      '$_identity\n1\n$pid\n$config',
);

const _artifact = XrayInboundArtifact(
  tag: 'freely-operation',
  inbound: {
    'tag': 'freely-operation',
    'protocol': 'synthetic',
    'secret': 'SECRET_SENTINEL',
  },
);

class _Executor implements SshCommandExecutor {
  new(this.responses);
  final List<Object> responses;
  final commands = <String>[];
  final inputs = <List<int>>[];
  final originalInputs = <Uint8List>[];
  final limits = <int>[];

  @override
  Future<SshCommandResult> executeCommand(
    String command, {
    required Duration timeout,
    int maxOutputBytes = 65536,
    Uint8List? stdin,
  }) async {
    commands.add(command);
    limits.add(maxOutputBytes);
    if (stdin != null) {
      inputs.add(List.of(stdin));
      originalInputs.add(stdin);
    }
    final response = responses.removeAt(0);
    if (response is Future<SshCommandResult>) return await response;
    if (response is SshCommandResult) return response;
    throw response as Exception;
  }
}

TypeMatcher<XrayRuntimeException> _failure(XrayRuntimeError error) =>
    isA<XrayRuntimeException>().having((e) => e.code, 'safe error', error);

void main() {
  test('merge preserves foreign nodes, ordering and unknown values', () {
    final source = <String, Object?>{
      'inbounds': <Object?>[
        {'tag': 'foreign-1', 'protocol': 'foreign'},
        {'tag': 'foreign-2', 'listen': '::1'},
      ],
      'outbounds': <Object?>[
        {'tag': 'existing', 'protocol': 'blackhole'},
      ],
      'routing': {
        'rules': <Object?>[
          {'outboundTag': 'existing'},
        ],
      },
      'dns': {
        'servers': <Object?>['localhost'],
      },
      'policy': {
        'levels': {
          '0': {'handshake': 4},
        },
      },
      'unknown': {
        'decimal': 0.125,
        'array': <Object?>[null, true, 'kept'],
      },
    };
    final result = XrayConfigDocument.merge(
      _snapshot(config: source),
      _artifact,
    );
    final decoded = jsonDecode(result.json) as Map<String, dynamic>;
    expect((decoded['inbounds'] as List).take(2), source['inbounds']);
    for (final key in source.keys.where((key) => key != 'inbounds')) {
      expect(decoded[key], source[key]);
    }
    expect(source['inbounds'], hasLength(2));
    expect(result.alreadyPresent, false);
    expect(result.toString(), isNot(contains('SECRET_SENTINEL')));
  });

  const replacement = XrayInboundArtifact(
    tag: 'freely-operation',
    inbound: {
      'tag': 'freely-operation',
      'protocol': 'synthetic',
      'secret': 'SECRET_SENTINEL',
      'port': 2443,
    },
  );
  Map<String, Object?> editableConfig() => {
    'inbounds': <Object?>[
      {'tag': 'unmanaged-first', 'protocol': 'foreign', 'port': 1000},
      _artifact.inbound,
      {
        'tag': 'unmanaged-last',
        'settings': <Object?>[null, true, 0.125],
      },
    ],
    'outbounds': <Object?>[
      {'protocol': 'blackhole'},
    ],
    'routing': {
      'rules': <Object?>[
        {
          'inboundTag': ['foreign'],
        },
      ],
    },
    'dns': {
      'servers': ['localhost'],
    },
    'unknown': {
      'nested': <Object?>[
        {'key': 'preserved'},
      ],
    },
  };
  for (final remove in [false, true]) {
    XrayRuntimeCandidate candidate(
      XrayRuntimeSnapshot snapshot,
      SshXrayRuntime runtime,
    ) => remove
        ? runtime.remove(snapshot, expected: _artifact)
        : runtime.replace(
            snapshot,
            expected: _artifact,
            replacement: replacement,
          );
    final operation = remove ? 'remove' : 'replace';
    test(
      '$operation preserves foreign nodes, settings and original snapshot',
      () {
        final source = editableConfig();
        final original = jsonEncode(source);
        final result = candidate(
          _snapshot(config: source),
          SshXrayRuntime(_Executor([])),
        );
        final decoded = jsonDecode(result.json) as Map<String, dynamic>;
        final originalInbounds = source['inbounds']! as List<Object?>;
        expect(
          decoded['inbounds'],
          remove
              ? [originalInbounds.first, originalInbounds.last]
              : [
                  originalInbounds.first,
                  replacement.inbound,
                  originalInbounds.last,
                ],
        );
        for (final key in source.keys.where((key) => key != 'inbounds')) {
          expect(decoded[key], source[key]);
        }
        expect(jsonEncode(source), original);
        expect(result.alreadyPresent, false);
        expect(result.ownedTag, _artifact.tag);
      },
    );
    test('$operation refuses changed owned inbound without SSH dispatch', () {
      final source = editableConfig();
      (source['inbounds']! as List<Object?>)[1] = {
        ..._artifact.inbound,
        'secret': 'FOREIGN_SENTINEL',
      };
      final executor = _Executor([]);
      expect(
        () => candidate(_snapshot(config: source), SshXrayRuntime(executor)),
        throwsA(_failure(XrayRuntimeError.configurationConflict)),
      );
      expect(executor.commands, isEmpty);
    });
    for (final duplicateOwned in [false, true]) {
      test(
        '$operation duplicate ${duplicateOwned ? 'owned' : 'foreign'} tags',
        () {
          final source = editableConfig();
          (source['inbounds']! as List<Object?>).add(
            duplicateOwned ? _artifact.inbound : {'tag': 'unmanaged-first'},
          );
          expect(
            () => candidate(
              _snapshot(config: source),
              SshXrayRuntime(_Executor([])),
            ),
            throwsA(_failure(XrayRuntimeError.configurationConflict)),
          );
        },
      );
    }
    test('$operation refuses actual mutation on inactive snapshot', () {
      expect(
        () => candidate(
          _snapshot(config: editableConfig(), active: false),
          SshXrayRuntime(_Executor([])),
        ),
        throwsA(_failure(XrayRuntimeError.applyFailed)),
      );
    });
    test(
      '$operation full candidate rejection preserves existing apply gate',
      () async {
        final executor = _Executor([
          const SshCommandResult(exitCode: 90, stderr: 'SECRET_SENTINEL'),
        ]);
        final runtime = SshXrayRuntime(executor);
        final snapshot = _snapshot(config: editableConfig());
        final change = candidate(snapshot, runtime);
        await expectLater(
          runtime.apply(
            snapshot,
            change,
            operationId: 'fresh-$operation',
            verifyReadiness: () async => true,
          ),
          throwsA(_failure(XrayRuntimeError.validationFailed)),
        );
        expect(executor.commands, hasLength(1));
        final stdin = utf8.decode(executor.inputs.single);
        final encoded = stdin.trim().split('\n').last;
        expect(utf8.decode(base64Decode(encoded)), change.json);
        expect(executor.commands.single, isNot(contains('SECRET_SENTINEL')));
      },
    );
    test(
      '$operation readiness failure recovers with fresh operation identity',
      () async {
        final executor = _Executor([
          _response(),
          const SshCommandResult(exitCode: 93),
        ]);
        final runtime = SshXrayRuntime(executor);
        final snapshot = _snapshot(config: editableConfig());
        final result = await runtime.apply(
          snapshot,
          candidate(snapshot, runtime),
          operationId: 'fresh-$operation',
          verifyReadiness: () async => false,
        );
        expect(result.status, XrayRuntimeApplyStatus.recovered);
        expect(executor.commands, hasLength(2));
        expect(
          utf8.decode(executor.inputs.last),
          contains('fresh-$operation\nrecover\n'),
        );
      },
    );
  }
  test('replacement cannot change owned tag or create missing target', () {
    final runtime = SshXrayRuntime(_Executor([]));
    expect(
      () => runtime.replace(
        _snapshot(config: editableConfig()),
        expected: _artifact,
        replacement: const XrayInboundArtifact(
          tag: 'freely-other',
          inbound: {'tag': 'freely-other'},
        ),
      ),
      throwsA(_failure(XrayRuntimeError.configurationConflict)),
    );
    expect(
      () => runtime.replace(
        _snapshot(),
        expected: _artifact,
        replacement: replacement,
      ),
      throwsA(_failure(XrayRuntimeError.configurationConflict)),
    );
  });
  test('desired replacement and absent deletion preserve no-op config', () {
    final runtime = SshXrayRuntime(_Executor([]));
    final source = editableConfig();
    (source['inbounds']! as List<Object?>)[1] = replacement.inbound;
    final result = runtime.replace(
      _snapshot(config: source),
      expected: _artifact,
      replacement: replacement,
    );
    expect(result.alreadyPresent, true);
    expect(jsonDecode(result.json), source);
    final absent = runtime.remove(
      _snapshot(active: false),
      expected: _artifact,
    );
    expect(absent.alreadyPresent, true);
    expect(jsonDecode(absent.json), isEmpty);
  });
  test('replacement bounds complete candidate before dispatch', () {
    final executor = _Executor([]);
    final runtime = SshXrayRuntime(executor);
    expect(
      () => runtime.replace(
        _snapshot(config: editableConfig()),
        expected: _artifact,
        replacement: XrayInboundArtifact(
          tag: _artifact.tag,
          inbound: {
            ..._artifact.inbound,
            'oversized': 'x' * XrayConfigDocument.maxBytes,
          },
        ),
      ),
      throwsA(_failure(XrayRuntimeError.invalidConfiguration)),
    );
    expect(executor.commands, isEmpty);
  });

  test('bootstrap alone receives direct outbound', () {
    expect(
      (jsonDecode(XrayConfigDocument.merge(_snapshot(), _artifact).json)
          as Map<String, Object?>)['outbounds'],
      [
        {'protocol': 'freedom'},
      ],
    );
    expect(
      (jsonDecode(
        XrayConfigDocument.merge(
          _snapshot(config: {'dns': {}}),
          _artifact,
        ).json,
      ) as Map<String, Object?>).containsKey('outbounds'),
      false,
    );
  });

  test('identical tagged artifact is no-op regardless object key order', () {
    final existing = <String, Object?>{
      'secret': 'SECRET_SENTINEL',
      'protocol': 'synthetic',
      'tag': 'freely-operation',
    };
    expect(
      XrayConfigDocument.merge(
        _snapshot(
          config: {
            'inbounds': <Object?>[existing],
          },
        ),
        _artifact,
      ).alreadyPresent,
      true,
    );
  });

  test('same tag with different content is conflict', () {
    expect(
      () => XrayConfigDocument.merge(
        _snapshot(
          config: {
            'inbounds': <Object?>[
              {'tag': 'freely-operation', 'protocol': 'other'},
            ],
          },
        ),
        _artifact,
      ),
      throwsA(_failure(XrayRuntimeError.configurationConflict)),
    );
  });

  for (final invalid in [
    '{"dns":1,"dns":2}',
    r'{"nested":{"x":1,"\u0078":2}}',
    '{"number":9007199254740993}',
    '{"number":0.123456789012345678901}',
    '{"number":1e999}',
    '{"number":NaN}',
    '{"x":[1,]}',
    '[]',
  ]) {
    test('lossless parser refuses $invalid', () {
      expect(
        () => XrayConfigDocument.parse(invalid),
        throwsA(_failure(XrayRuntimeError.invalidConfiguration)),
      );
    });
  }

  test('lossless parser accepts exact decimal and exponent values', () {
    expect(XrayConfigDocument.parse('{"x":1e3,"y":0.125,"z":-0}'), {
      'x': 1000.0,
      'y': 0.125,
      'z': 0,
    });
  });

  test('parser rejects excess bytes and nesting', () {
    expect(
      () => XrayConfigDocument.parse(
        '{"x":"${'x' * XrayConfigDocument.maxBytes}"}',
      ),
      throwsA(_failure(XrayRuntimeError.invalidConfiguration)),
    );
    expect(
      () => XrayConfigDocument.parse('{"x":${'[' * 65}0${']' * 65}}'),
      throwsA(_failure(XrayRuntimeError.invalidConfiguration)),
    );
  });

  for (final entry in <int, XrayRuntimeError>{
    74: XrayRuntimeError.permissionDenied,
    83: XrayRuntimeError.missingCore,
    84: XrayRuntimeError.unsupportedLayout,
    85: XrayRuntimeError.unsupportedVersion,
    87: XrayRuntimeError.invalidConfiguration,
    88: XrayRuntimeError.configurationConflict,
  }.entries) {
    test('discovery safe category ${entry.key}', () async {
      final executor = _Executor([
        SshCommandResult(exitCode: entry.key, stderr: 'SECRET_SENTINEL'),
      ]);
      await expectLater(
        SshXrayRuntime(executor).inspect(),
        throwsA(_failure(entry.value)),
      );
      expect(executor.commands, hasLength(1));
      expect(executor.commands.single, isNot(contains('SECRET_SENTINEL')));
    });
  }

  test('discovery decodes bounded restricted snapshot', () async {
    final executor = _Executor([_response(config: '{"unknown":true}')]);
    final result = await SshXrayRuntime(executor).inspect();
    expect(result.config, {'unknown': true});
    expect(result.mainPid, 13);
    expect(executor.limits.single, lessThanOrEqualTo(1048576));
    expect(result.toString(), isNot(contains('unknown')));
  });

  test('candidate test failure submits no followup or restart', () async {
    final executor = _Executor([
      const SshCommandResult(exitCode: 90, stderr: 'SECRET_SENTINEL'),
    ]);
    final runtime = SshXrayRuntime(executor);
    await expectLater(
      runtime.apply(
        _snapshot(),
        runtime.merge(_snapshot(), _artifact),
        operationId: 'operation',
        verifyReadiness: () async => true,
      ),
      throwsA(_failure(XrayRuntimeError.validationFailed)),
    );
    expect(executor.commands, hasLength(1));
    expect(
      executor.commands.single.indexOf('run -test -format=json -config'),
      lessThan(executor.commands.single.indexOf('state committing')),
    );
    expect(
      executor.commands.single.indexOf('state committing'),
      lessThan(executor.commands.single.indexOf('state applied')),
    );
  });

  test(
    'applied is confirmed only after readiness then fresh evidence',
    () async {
      final executor = _Executor([_response(), _response()]);
      final runtime = SshXrayRuntime(executor);
      var readyCalls = 0;
      final result = await runtime.apply(
        _snapshot(),
        runtime.merge(_snapshot(), _artifact),
        operationId: 'operation',
        sudoPassword: 'synthetic-password',
        verifyReadiness: () async {
          expect(executor.commands, hasLength(1));
          readyCalls++;
          return true;
        },
      );
      expect(result.status, XrayRuntimeApplyStatus.applied);
      expect(readyCalls, 1);
      expect(
        utf8.decode(executor.inputs[0]),
        startsWith('synthetic-password\nFREELY_RUNTIME_INPUT_V1\noperation\n'),
      );
      expect(
        utf8.decode(executor.inputs[1]),
        'synthetic-password\nFREELY_RUNTIME_INPUT_V1\noperation\nconfirm\n',
      );
      expect(executor.commands.join(), isNot(contains('synthetic-password')));
      expect(executor.commands.join(), isNot(contains('SECRET_SENTINEL')));
      expect(executor.originalInputs.expand((v) => v), everyElement(0));
    },
  );

  test('failed listener invokes owned recovery', () async {
    final executor = _Executor([
      _response(),
      const SshCommandResult(exitCode: 93),
    ]);
    final runtime = SshXrayRuntime(executor);
    final result = await runtime.apply(
      _snapshot(),
      runtime.merge(_snapshot(), _artifact),
      operationId: 'operation',
      verifyReadiness: () async => false,
    );
    expect(result.status, XrayRuntimeApplyStatus.recovered);
    expect(
      utf8.decode(executor.inputs.last),
      'FREELY_RUNTIME_INPUT_V1\noperation\nrecover\n',
    );
  });

  test('failed restoration stays unconfirmed', () async {
    final executor = _Executor([
      _response(),
      const SshCommandResult(exitCode: 92),
    ]);
    final runtime = SshXrayRuntime(executor);
    expect(
      (await runtime.apply(
        _snapshot(),
        runtime.merge(_snapshot(), _artifact),
        operationId: 'operation',
        verifyReadiness: () async => false,
      )).status,
      XrayRuntimeApplyStatus.unconfirmed,
    );
  });

  test(
    'lost SSH after submitted mutation has no blind retry or recovery',
    () async {
      final executor = _Executor([
        const SshCommandException(
          SshCommandError.timeout,
          submitted: true,
          stderr: 'SECRET_SENTINEL',
        ),
      ]);
      final runtime = SshXrayRuntime(executor);
      expect(
        (await runtime.apply(
          _snapshot(),
          runtime.merge(_snapshot(), _artifact),
          operationId: 'operation',
          verifyReadiness: () async => true,
        )).status,
        XrayRuntimeApplyStatus.unconfirmed,
      );
      expect(executor.commands, hasLength(1));
    },
  );

  test(
    'readiness exception preserves receipt without blind recovery',
    () async {
      final executor = _Executor([_response()]);
      final runtime = SshXrayRuntime(executor);
      expect(
        (await runtime.apply(
          _snapshot(),
          runtime.merge(_snapshot(), _artifact),
          operationId: 'operation',
          verifyReadiness: () async =>
              throw const SshCommandException(SshCommandError.unavailable),
        )).status,
        XrayRuntimeApplyStatus.unconfirmed,
      );
      expect(executor.commands, hasLength(1));
    },
  );

  test('fresh confirmation with different process cannot be success', () async {
    final executor = _Executor([_response(), _response(pid: 14)]);
    final runtime = SshXrayRuntime(executor);
    expect(
      (await runtime.apply(
        _snapshot(),
        runtime.merge(_snapshot(), _artifact),
        operationId: 'operation',
        verifyReadiness: () async => true,
      )).status,
      XrayRuntimeApplyStatus.unconfirmed,
    );
  });

  test(
    'no-op checks current snapshot and readiness without mutation',
    () async {
      final config = {
        'inbounds': <Object?>[_artifact.inbound],
      };
      final snapshot = _snapshot(config: config);
      final executor = _Executor([
        _response(digest: _digest, pid: 12, config: jsonEncode(config)),
        _response(digest: _digest, pid: 12, config: jsonEncode(config)),
      ]);
      final runtime = SshXrayRuntime(executor);
      expect(
        (await runtime.apply(
          snapshot,
          runtime.merge(snapshot, _artifact),
          operationId: 'operation',
          verifyReadiness: () async => true,
        )).status,
        XrayRuntimeApplyStatus.alreadyPresent,
      );
      expect(executor.commands, hasLength(2));
      expect(
        executor.inputs.every(
          (v) => utf8.decode(v) == 'FREELY_RUNTIME_INPUT_V1\n',
        ),
        true,
      );
    },
  );

  test(
    'read-only reconcile never executes service or mutation script',
    () async {
      final executor = _Executor([_response(receipt: 'confirmed')]);
      final result = await SshXrayRuntime(executor).reconcile('operation');
      expect(result.status, XrayRuntimeApplyStatus.applied);
      expect(
        utf8.decode(executor.inputs.single),
        'FREELY_RUNTIME_INPUT_V1\noperation\n',
      );
      expect(executor.commands.single.endsWith("'\n"), true);
      expect(XrayRuntimeCommands.receipt, isNot(contains('recover &&')));
      expect(XrayRuntimeCommands.receipt, isNot(contains('state confirmed')));
    },
  );

  for (final receipt in ['rejected', 'conflict']) {
    test('proven precommit receipt $receipt is readonly rejection', () async {
      final executor = _Executor([_response(receipt: receipt)]);
      expect(
        (await SshXrayRuntime(executor).reconcile('operation')).status,
        XrayRuntimeApplyStatus.rejected,
      );
      expect(executor.commands, hasLength(1));
      expect(executor.commands.single, isNot(contains('/usr/bin/sudo')));
    });
  }

  test('late recovery drift receipt remains unconfirmed', () async {
    final executor = _Executor([_response(receipt: 'unconfirmed')]);
    expect(
      (await SshXrayRuntime(executor).reconcile('operation')).status,
      XrayRuntimeApplyStatus.unconfirmed,
    );
  });

  test('sudo refusal before root script has permission category', () async {
    final executor = _Executor([
      const SshCommandResult(
        exitCode: 1,
        stderr: 'password required SECRET_SENTINEL',
      ),
    ]);
    await expectLater(
      SshXrayRuntime(executor).inspect(privileged: true),
      throwsA(_failure(XrayRuntimeError.permissionDenied)),
    );
    expect(executor.commands, hasLength(1));
  });

  test('root script exit1 is not mistaken for sudo refusal', () async {
    final executor = _Executor([
      const SshCommandResult(exitCode: 1, stdout: 'FREELY_RUNTIME_STARTED\n'),
    ]);
    await expectLater(
      SshXrayRuntime(executor).inspect(privileged: true),
      throwsA(_failure(XrayRuntimeError.commandFailed)),
    );
  });

  test(
    'known root-start prefix stripped from protected runtime output',
    () async {
      final response = _response();
      final executor = _Executor([
        SshCommandResult(
          exitCode: 0,
          stdout: 'FREELY_RUNTIME_STARTED\n${response.stdout}',
        ),
      ]);
      expect(
        (await SshXrayRuntime(executor).inspect(privileged: true)).mainPid,
        13,
      );
    },
  );

  test('ordinary discovery and receipt inspection never use sudo', () async {
    final executor = _Executor([_response(), _response(receipt: 'confirmed')]);
    final runtime = SshXrayRuntime(executor);
    await runtime.inspect();
    await runtime.reconcile('operation');
    expect(executor.commands.join(), isNot(contains('/usr/bin/sudo')));
    expect(
      executor.commands.join(),
      isNot(contains(r'[ "$(/usr/bin/id -u)" = 0 ] || exit 74')),
    );
  });

  test('password cannot silently escalate a read-only inspection', () async {
    final executor = _Executor([]);
    await expectLater(
      SshXrayRuntime(executor).inspect(sudoPassword: 'synthetic'),
      throwsA(_failure(XrayRuntimeError.permissionDenied)),
    );
    expect(executor.commands, isEmpty);
  });

  test('parallel same-instance apply is excluded until completion', () async {
    final pending = Completer<SshCommandResult>();
    final executor = _Executor([pending.future]);
    final runtime = SshXrayRuntime(executor);
    final first = runtime.apply(
      _snapshot(),
      runtime.merge(_snapshot(), _artifact),
      operationId: 'operation',
      verifyReadiness: () async => true,
    );
    await expectLater(
      runtime.apply(
        _snapshot(),
        runtime.merge(_snapshot(), _artifact),
        operationId: 'other',
        verifyReadiness: () async => true,
      ),
      throwsA(_failure(XrayRuntimeError.busy)),
    );
    pending.complete(const SshCommandResult(exitCode: 92));
    expect((await first).status, XrayRuntimeApplyStatus.unconfirmed);
    expect(executor.commands, hasLength(1));
  });

  test('oversized framed input is refused before submission', () async {
    final executor = _Executor([]);
    final runtime = SshXrayRuntime(executor);
    final candidate = runtime.merge(
      _snapshot(),
      XrayInboundArtifact(
        tag: 'freely-operation',
        inbound: {'tag': 'freely-operation', 'value': 'x' * 45900},
      ),
    );
    await expectLater(
      runtime.apply(
        _snapshot(),
        candidate,
        operationId: 'operation',
        sudoPassword: 'p' * 4096,
        verifyReadiness: () async => true,
      ),
      throwsA(_failure(XrayRuntimeError.invalidConfiguration)),
    );
    expect(executor.commands, isEmpty);
  });

  test('fixed framing marker cannot equal password', () async {
    final executor = _Executor([_response()]);
    await SshXrayRuntime(executor)
        .inspect(sudoPassword: 'FREELY_RUNTIME_INPUT_V1', privileged: true);
    expect(
      utf8.decode(executor.inputs.single),
      'FREELY_RUNTIME_INPUT_V1\nFREELY_RUNTIME_INPUT_V2\n',
    );
    expect(executor.commands.single, contains('FREELY_RUNTIME_INPUT_V2'));
    expect(
      executor.commands.single,
      isNot(contains('FREELY_RUNTIME_INPUT_V1')),
    );
  });

  test(
    'unparseable result after submission cannot be ordinary failure',
    () async {
      final executor = _Executor([
        const SshCommandResult(exitCode: 0, stdout: 'invalid SECRET_SENTINEL'),
      ]);
      final runtime = SshXrayRuntime(executor);
      expect(
        (await runtime.apply(
          _snapshot(),
          runtime.merge(_snapshot(), _artifact),
          operationId: 'operation',
          verifyReadiness: () async => true,
        )).status,
        XrayRuntimeApplyStatus.unconfirmed,
      );
      expect(executor.commands, hasLength(1));
    },
  );

  test('extensionless staged candidate explicitly selects JSON parser', () {
    expect(
      XrayRuntimeCommands.apply,
      contains(
        r'run -test -format=json -config "$operation_directory/candidate"',
      ),
    );
    expect(XrayRuntimeCommands.apply, isNot(contains('run -test -config')));
    expect(
      XrayRuntimeCommands.apply.indexOf('run -test -format=json'),
      lessThan(XrayRuntimeCommands.apply.indexOf('state committing')),
    );
  });

  test('remote commands guard layout, drift and owned restoration', () {
    expect(
      XrayRuntimeCommands.common,
      contains('ExecStartPre ExecStartPost ExecStop ExecStopPost'),
    );
    expect(
      XrayRuntimeCommands.common,
      contains('Environment EnvironmentFiles RootDirectory RootImage'),
    );
    expect(XrayRuntimeCommands.common, contains(r'[ ! -L "$config" ]'));
    expect(
      XrayRuntimeCommands.apply,
      anyOf(contains('flock'), contains('lock ||')),
    );
    expect(XrayRuntimeCommands.apply, contains('/usr/bin/chmod 640'));
    expect(
      XrayRuntimeCommands.common,
      contains(r'[ "$(digest "$config")" = "$expected_candidate" ]'),
    );
    expect(XrayRuntimeCommands.common, isNot(contains('rm -rf')));
    expect(XrayRuntimeCommands.apply, isNot(contains('daemon-reload')));
  });
}
