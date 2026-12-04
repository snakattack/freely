import 'dart:typed_data';

abstract interface class SshCommandExecutor {
  Future<SshCommandResult> executeCommand(
    String command, {
    required Duration timeout,
    int maxOutputBytes = 65536,
    Uint8List? stdin,
  });
}

class SshCommandResult {
  const new({required this.exitCode, this.stdout = '', this.stderr = ''});

  final int exitCode;
  final String stdout;
  final String stderr;

  @override
  String toString() => 'SshCommandResult(exitCode: $exitCode)';
}

enum SshCommandError {
  unavailable,
  busy,
  invalidRequest,
  timeout,
  outputLimit,
  unconfirmed,
}

class SshCommandException implements Exception {
  const new(this.code, {this.stderr = '', this.submitted = false});

  final SshCommandError code;
  final String stderr;
  final bool submitted;

  @override
  String toString() => 'SshCommandException(${code.name})';
}
