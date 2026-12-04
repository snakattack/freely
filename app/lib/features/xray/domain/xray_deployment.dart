const supportedXrayVersion = 'v26.3.27';

enum XrayDeploymentStatus { installed, alreadyInstalled, versionMismatch }

class XrayDeploymentResult {
  const new(this.status, {required this.installedVersion});

  final XrayDeploymentStatus status;
  final String installedVersion;
  String get requiredVersion => supportedXrayVersion;
}

enum XrayRemovalStatus { removed, alreadyAbsent }

class XrayRemovalResult {
  const new(this.status);

  final XrayRemovalStatus status;
}

enum XrayDeploymentError {
  invalidSudoPassword,
  commandFailed,
  unknownInstallation,
  downloadFailed,
  installerFailed,
  executableUnavailable,
  installedVersionMismatch,
  invalidExpectedVersion,
  installationChanged,
  unsupportedInstallation,
  removalFailed,
  executableStillAvailable,
}

class XrayDeploymentException implements Exception {
  const new(
    this.code, {
    this.stderr = '',
    this.installedVersion,
    this.commandSubmitted = false,
  });

  final XrayDeploymentError code;
  final String stderr;
  final String? installedVersion;
  final bool commandSubmitted;
  String get requiredVersion => supportedXrayVersion;

  @override
  String toString() => 'XrayDeploymentException(${code.name})';
}
