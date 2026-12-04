import 'dart:convert';
import 'dart:typed_data';

import 'package:freely/core/ssh/ssh_command_executor.dart';
import 'package:freely/features/servers/domain/server_sudo_password.dart';
import 'package:freely/features/xray/data/xray_config_document.dart';
import 'package:freely/features/xray/data/xray_runtime_commands.dart';
import 'package:freely/features/xray/domain/xray_deployment.dart';
import 'package:freely/features/xray/domain/xray_runtime.dart';

class SshXrayRuntime implements XrayRuntime {
  new(this.executor);

  final SshCommandExecutor executor;
  bool _mutating = false;

  @override
  Future<XrayRuntimeSnapshot> inspect({
    String? sudoPassword,
    bool privileged = false,
  }) async {
    final result = await _execute(
      XrayRuntimeCommands.inspect,
      sudoPassword: sudoPassword,
      privileged: privileged,
    );
    _requireSuccess(result);
    return _snapshot(result.stdout);
  }

  @override
  XrayRuntimeCandidate merge(
    XrayRuntimeSnapshot snapshot,
    XrayInboundArtifact artifact,
  ) => XrayConfigDocument.merge(snapshot, artifact);

  @override
  XrayRuntimeCandidate replace(
    XrayRuntimeSnapshot snapshot, {
    required XrayInboundArtifact expected,
    required XrayInboundArtifact replacement,
  }) => XrayConfigDocument.replace(
    snapshot,
    expected: expected,
    replacement: replacement,
  );

  @override
  XrayRuntimeCandidate remove(
    XrayRuntimeSnapshot snapshot, {
    required XrayInboundArtifact expected,
  }) => XrayConfigDocument.remove(snapshot, expected: expected);

  @override
  Future<XrayRuntimeApplyResult> apply(
    XrayRuntimeSnapshot snapshot,
    XrayRuntimeCandidate candidate, {
    required String operationId,
    required Future<bool> Function() verifyReadiness,
    String? sudoPassword,
  }) async {
    if (_mutating) throw const XrayRuntimeException(XrayRuntimeError.busy);
    _operation(operationId);
    _hash(snapshot.digest);
    _hash(snapshot.serviceIdentity);
    XrayConfigDocument.parse(candidate.json);
    _mutating = true;
    try {
      if (candidate.alreadyPresent) {
        final current = await inspect(
          sudoPassword: sudoPassword,
          privileged: true,
        );
        if (current.digest != snapshot.digest ||
            current.serviceIdentity != snapshot.serviceIdentity) {
          throw const XrayRuntimeException(
            XrayRuntimeError.configurationConflict,
          );
        }
        if (!current.active || !await verifyReadiness()) {
          throw const XrayRuntimeException(XrayRuntimeError.applyFailed);
        }
        final confirmed = await inspect(
          sudoPassword: sudoPassword,
          privileged: true,
        );
        if (confirmed.digest != current.digest ||
            !confirmed.active ||
            confirmed.mainPid != current.mainPid ||
            confirmed.serviceIdentity != current.serviceIdentity) {
          return const XrayRuntimeApplyResult(
            XrayRuntimeApplyStatus.unconfirmed,
          );
        }
        return XrayRuntimeApplyResult(
          XrayRuntimeApplyStatus.alreadyPresent,
          snapshot: confirmed,
        );
      }
      final header =
          '$operationId\n${snapshot.digest}\n'
          '${snapshot.serviceIdentity}\n${snapshot.mainPid}\n'
          '${snapshot.active ? 1 : 0}\n';
      final payload = '$header${base64Encode(utf8.encode(candidate.json))}\n';
      final result = await _execute(
        XrayRuntimeCommands.apply,
        sudoPassword: sudoPassword,
        input: payload,
        mutation: true,
      );
      if (result.exitCode == 93) {
        return const XrayRuntimeApplyResult(XrayRuntimeApplyStatus.recovered);
      }
      if (result.exitCode == 91 || result.exitCode == 92) {
        return const XrayRuntimeApplyResult(XrayRuntimeApplyStatus.unconfirmed);
      }
      _requireSuccess(result, mutation: true);
      XrayRuntimeSnapshot provisional;
      try {
        provisional = _snapshot(result.stdout);
      } on XrayRuntimeException {
        return const XrayRuntimeApplyResult(XrayRuntimeApplyStatus.unconfirmed);
      }
      if (!provisional.active ||
          provisional.mainPid == 0 ||
          provisional.mainPid == snapshot.mainPid ||
          provisional.serviceIdentity != snapshot.serviceIdentity) {
        return const XrayRuntimeApplyResult(XrayRuntimeApplyStatus.unconfirmed);
      }
      bool ready;
      try {
        ready = await verifyReadiness();
      } on Object {
        return XrayRuntimeApplyResult(
          XrayRuntimeApplyStatus.unconfirmed,
          snapshot: provisional,
        );
      }
      final completed = await _execute(
        XrayRuntimeCommands.finalize,
        sudoPassword: sudoPassword,
        input: '$operationId\n${ready ? 'confirm' : 'recover'}\n',
        mutation: true,
      );
      if (completed.exitCode == 93) {
        return const XrayRuntimeApplyResult(XrayRuntimeApplyStatus.recovered);
      }
      if (completed.exitCode != 0) {
        return const XrayRuntimeApplyResult(XrayRuntimeApplyStatus.unconfirmed);
      }
      XrayRuntimeSnapshot confirmed;
      try {
        confirmed = _snapshot(completed.stdout);
      } on XrayRuntimeException {
        return const XrayRuntimeApplyResult(XrayRuntimeApplyStatus.unconfirmed);
      }
      if (!confirmed.active ||
          confirmed.mainPid != provisional.mainPid ||
          confirmed.digest != provisional.digest ||
          confirmed.serviceIdentity != provisional.serviceIdentity) {
        return const XrayRuntimeApplyResult(XrayRuntimeApplyStatus.unconfirmed);
      }
      return XrayRuntimeApplyResult(
        XrayRuntimeApplyStatus.applied,
        snapshot: confirmed,
      );
    } on XrayRuntimeException catch (error) {
      if (error.code == XrayRuntimeError.unconfirmed) {
        return const XrayRuntimeApplyResult(XrayRuntimeApplyStatus.unconfirmed);
      }
      rethrow;
    } finally {
      _mutating = false;
    }
  }

  @override
  Future<XrayRuntimeApplyResult> reconcile(
    String operationId, {
    String? sudoPassword,
    bool privileged = false,
  }) async {
    _operation(operationId);
    final result = await _execute(
      XrayRuntimeCommands.receipt,
      sudoPassword: sudoPassword,
      privileged: privileged,
      input: '$operationId\n',
    );
    if (result.exitCode == 91) {
      return const XrayRuntimeApplyResult(XrayRuntimeApplyStatus.unconfirmed);
    }
    _requireSuccess(result);
    final lines = result.stdout.split('\n');
    if (lines.length < 3 || lines[0] != 'FREELY_RECEIPT') {
      throw const XrayRuntimeException(XrayRuntimeError.commandFailed);
    }
    final snapshot = _snapshot(lines.skip(2).join('\n'));
    final status = switch (lines[1]) {
      'confirmed' => XrayRuntimeApplyStatus.applied,
      'recovered' => XrayRuntimeApplyStatus.recovered,
      'rejected' || 'conflict' => XrayRuntimeApplyStatus.rejected,
      _ => XrayRuntimeApplyStatus.unconfirmed,
    };
    return XrayRuntimeApplyResult(status, snapshot: snapshot);
  }

  Future<SshCommandResult> _execute(
    String script, {
    String? sudoPassword,
    String input = '',
    bool mutation = false,
    bool privileged = true,
  }) async {
    if (sudoPassword != null &&
        (!privileged || !ServerSudoPassword.isValid(sudoPassword))) {
      throw const XrayRuntimeException(XrayRuntimeError.permissionDenied);
    }
    var common = XrayRuntimeCommands.common.replaceAll(
      '@VERSION@',
      supportedXrayVersion.substring(1),
    );
    if (!privileged) {
      common = common.replaceAll(
        r'[ "$(/usr/bin/id -u)" = 0 ] || exit 74'
            '\n',
        '',
      );
    }
    final marker = sudoPassword == 'FREELY_RUNTIME_INPUT_V1'
        ? 'FREELY_RUNTIME_INPUT_V2'
        : 'FREELY_RUNTIME_INPUT_V1';
    final framing =
        'IFS= read -r first || exit 87\n'
        'if [ "\$first" != $marker ]; then\n'
        '  IFS= read -r first || exit 87\n'
        'fi\n'
        '[ "\$first" = $marker ] || exit 87\n';
    final started = privileged ? "printf 'FREELY_RUNTIME_STARTED\\n'\n" : '';
    final quoted = '$started$framing$common\n$script'.replaceAll("'", r"'\''");
    final sudo = sudoPassword == null
        ? '/usr/bin/sudo -n --'
        : "/usr/bin/sudo -S -p '' --";
    const shell =
        '/usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C /bin/bash';
    final command = privileged
        ? 'if [ "\$(/usr/bin/id -u)" = 0 ]; then\n'
              "exec $shell -c '$quoted'\nfi\n"
              "exec $sudo $shell -c '$quoted'\n"
        : "exec $shell -c '$quoted'\n";
    final bytes = Uint8List.fromList(
      utf8.encode(
        '${sudoPassword == null ? '' : '$sudoPassword\n'}$marker\n$input',
      ),
    );
    if (bytes.length > 65536) {
      bytes.fillRange(0, bytes.length, 0);
      throw const XrayRuntimeException(XrayRuntimeError.invalidConfiguration);
    }
    try {
      final result = await executor.executeCommand(
        command,
        timeout: mutation
            ? const Duration(seconds: 90)
            : const Duration(seconds: 15),
        maxOutputBytes: XrayConfigDocument.maxBytes + 4096,
        stdin: bytes,
      );
      const proof = 'FREELY_RUNTIME_STARTED\n';
      final began = result.stdout.startsWith(proof);
      if (privileged && result.exitCode == 1 && !began) {
        return const SshCommandResult(exitCode: 74);
      }
      return began
          ? SshCommandResult(
              exitCode: result.exitCode,
              stdout: result.stdout.substring(proof.length),
            )
          : result;
    } on SshCommandException catch (error) {
      throw XrayRuntimeException(
        mutation && error.submitted
            ? XrayRuntimeError.unconfirmed
            : XrayRuntimeError.commandFailed,
        commandSubmitted: mutation && error.submitted,
      );
    } on XrayRuntimeException {
      rethrow;
    } on Object {
      throw XrayRuntimeException(
        mutation
            ? XrayRuntimeError.unconfirmed
            : XrayRuntimeError.commandFailed,
        commandSubmitted: mutation,
      );
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  static XrayRuntimeSnapshot _snapshot(String output) {
    if (utf8.encode(output).length > XrayConfigDocument.maxBytes + 4096) {
      throw const XrayRuntimeException(XrayRuntimeError.invalidConfiguration);
    }
    final lines = output.split('\n');
    if (lines.length < 6 || lines[0] != 'FREELY_RUNTIME') {
      throw const XrayRuntimeException(XrayRuntimeError.commandFailed);
    }
    _hash(lines[1]);
    _hash(lines[2]);
    final pid = int.tryParse(lines[4]);
    if (!{'0', '1'}.contains(lines[3]) || pid == null || pid < 0) {
      throw const XrayRuntimeException(XrayRuntimeError.commandFailed);
    }
    return XrayRuntimeSnapshot(
      config: XrayConfigDocument.parse(lines.skip(5).join('\n')),
      digest: lines[1],
      serviceIdentity: lines[2],
      active: lines[3] == '1',
      mainPid: pid,
    );
  }

  static void _hash(String value) {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(value)) {
      throw const XrayRuntimeException(XrayRuntimeError.invalidConfiguration);
    }
  }

  static void _operation(String value) {
    if (!RegExp(r'^[A-Za-z0-9-]{1,80}$').hasMatch(value)) {
      throw const XrayRuntimeException(XrayRuntimeError.invalidConfiguration);
    }
  }

  static void _requireSuccess(
    SshCommandResult result, {
    bool mutation = false,
  }) {
    if (result.exitCode == 0) return;
    throw XrayRuntimeException(switch (result.exitCode) {
      74 => XrayRuntimeError.permissionDenied,
      83 => XrayRuntimeError.missingCore,
      84 => XrayRuntimeError.unsupportedLayout,
      85 => XrayRuntimeError.unsupportedVersion,
      87 => XrayRuntimeError.invalidConfiguration,
      88 => XrayRuntimeError.configurationConflict,
      89 => XrayRuntimeError.busy,
      90 => XrayRuntimeError.validationFailed,
      92 => XrayRuntimeError.unconfirmed,
      _ => XrayRuntimeError.commandFailed,
    }, commandSubmitted: mutation);
  }
}
