abstract interface class XrayRuntime {
  Future<XrayRuntimeSnapshot> inspect({
    String? sudoPassword,
    bool privileged = false,
  });
  XrayRuntimeCandidate merge(
    XrayRuntimeSnapshot snapshot,
    XrayInboundArtifact artifact,
  );
  XrayRuntimeCandidate replace(
    XrayRuntimeSnapshot snapshot, {
    required XrayInboundArtifact expected,
    required XrayInboundArtifact replacement,
  });
  XrayRuntimeCandidate remove(
    XrayRuntimeSnapshot snapshot, {
    required XrayInboundArtifact expected,
  });
  Future<XrayRuntimeApplyResult> apply(
    XrayRuntimeSnapshot snapshot,
    XrayRuntimeCandidate candidate, {
    required String operationId,
    required Future<bool> Function() verifyReadiness,
    String? sudoPassword,
  });
  Future<XrayRuntimeApplyResult> reconcile(
    String operationId, {
    String? sudoPassword,
    bool privileged = false,
  });
}

class XrayInboundArtifact {
  const new({required this.tag, required this.inbound});
  final String tag;
  final Map<String, Object?> inbound;
}

class XrayRuntimeSnapshot {
  const new({
    required this.config,
    required this.digest,
    required this.serviceIdentity,
    required this.active,
    required this.mainPid,
  });
  final Map<String, Object?> config;
  final String digest;
  final String serviceIdentity;
  final bool active;
  final int mainPid;
  @override
  String toString() => 'XrayRuntimeSnapshot(active: $active)';
}

class XrayRuntimeCandidate {
  const new({
    required this.json,
    required this.ownedTag,
    required this.alreadyPresent,
  });
  final String json;
  final String ownedTag;
  final bool alreadyPresent;
  @override
  String toString() => 'XrayRuntimeCandidate(alreadyPresent: $alreadyPresent)';
}

enum XrayRuntimeApplyStatus {
  applied,
  alreadyPresent,
  recovered,
  rejected,
  unconfirmed,
}

class XrayRuntimeApplyResult {
  const new(this.status, {this.snapshot});
  final XrayRuntimeApplyStatus status;
  final XrayRuntimeSnapshot? snapshot;
}

enum XrayRuntimeError {
  missingCore,
  unsupportedVersion,
  unsupportedLayout,
  permissionDenied,
  invalidConfiguration,
  configurationConflict,
  commandFailed,
  busy,
  validationFailed,
  applyFailed,
  recoveryFailed,
  unconfirmed,
}

class XrayRuntimeException implements Exception {
  const new(this.code, {this.commandSubmitted = false});
  final XrayRuntimeError code;
  final bool commandSubmitted;
  @override
  String toString() => 'XrayRuntimeException(${code.name})';
}
