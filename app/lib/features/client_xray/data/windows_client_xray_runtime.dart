import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:freely/features/client_xray/data/xray_client_config.dart';
import 'package:freely/features/connections/domain/client_connection_runtime.dart';

class WindowsClientXrayRuntime implements ClientConnectionRuntime {
  new({MethodChannel? channel, bool? isWindows})
    : _channel = channel ?? const MethodChannel('freely/client_xray'),
      _isWindows = isWindows ?? Platform.isWindows;

  final MethodChannel _channel;
  final bool _isWindows;
  final _failures = StreamController<ClientRuntimeFailure>.broadcast();
  Timer? _monitor;
  String? _sessionId;
  ClientConnectionMode? _mode;
  bool _polling = false;
  bool _disposed = false;

  @override
  Stream<ClientRuntimeFailure> get failures => _failures.stream;

  Future<Map<Object?, Object?>> _invoke(
    String method, [
    Object? arguments,
  ]) async {
    if (!_isWindows || _disposed) {
      throw const ClientConnectionException(
        ClientConnectionError.unsupportedPlatform,
      );
    }
    try {
      final value = await _channel
          .invokeMethod<Object?>(method, arguments)
          .timeout(const Duration(seconds: 30));
      if (value is! Map<Object?, Object?>) {
        throw const ClientConnectionException(
          ClientConnectionError.recoveryFailed,
          recoveryRequired: true,
        );
      }
      final rawError = value['error'];
      if (rawError != null) {
        final code = ClientConnectionError.values
            .where((code) => code.name == rawError)
            .firstOrNull;
        throw ClientConnectionException(
          code ?? ClientConnectionError.recoveryFailed,
          recoveryRequired: code == null || value['recoveryRequired'] != false,
        );
      }
      return value;
    } on ClientConnectionException {
      rethrow;
    } on MissingPluginException {
      throw const ClientConnectionException(
        ClientConnectionError.runtimeMissing,
        recoveryRequired: true,
      );
    } on Object {
      throw const ClientConnectionException(
        ClientConnectionError.recoveryFailed,
        recoveryRequired: true,
      );
    }
  }

  bool _clean(Map<Object?, Object?> value) =>
      value['state'] == ClientConnectionStatus.disconnected.name &&
      value['cleanupVerified'] == true &&
      value['recoveryRequired'] == false;

  @override
  Future<ClientRuntimeCleanup> recover() async {
    if (!_isWindows) return const ClientRuntimeCleanup(verified: true);
    final value = await _invoke('recover');
    final verified = _clean(value);
    if (verified) {
      _sessionId = null;
      _mode = null;
      _monitor?.cancel();
    }
    return ClientRuntimeCleanup(verified: verified);
  }

  @override
  Future<ClientRuntimeReadiness> connect(
    PreparedClientConnection configuration,
  ) async {
    if (!_isWindows || _disposed) {
      throw const ClientConnectionException(
        ClientConnectionError.unsupportedPlatform,
      );
    }
    if (configuration is! XrayPreparedClientConnection) {
      throw const ClientConnectionException(
        ClientConnectionError.unsupportedProfile,
      );
    }
    if (_sessionId != null) {
      throw const ClientConnectionException(ClientConnectionError.busy);
    }
    _sessionId = configuration.sessionId;
    _mode = configuration.mode;
    final value = await _invoke('connect', configuration.toNativeRequest());
    if (_sessionId != configuration.sessionId ||
        _mode != configuration.mode ||
        _disposed) {
      throw const ClientConnectionException(ClientConnectionError.cancelled);
    }
    if (value['state'] != ClientConnectionStatus.connected.name ||
        value['sessionId'] != configuration.sessionId ||
        value['mode'] != configuration.mode.name ||
        value['recoveryRequired'] != false) {
      throw const ClientConnectionException(
        ClientConnectionError.runtimeStartup,
        recoveryRequired: true,
      );
    }
    final readiness = ClientRuntimeReadiness(
      sessionId: configuration.sessionId,
      mode: configuration.mode,
      runtimeAlive: value['runtimeAlive'] == true,
      integrationReady: value['integrationReady'] == true,
      trafficVerified: value['trafficVerified'] == true,
    );
    if (readiness.ready) {
      _monitor?.cancel();
      _monitor = Timer.periodic(
        const Duration(seconds: 3),
        (_) => unawaited(_poll()),
      );
    }
    return readiness;
  }

  Future<void> _poll() async {
    final sessionId = _sessionId;
    final mode = _mode;
    if (_polling || _disposed || sessionId == null || mode == null) return;
    _polling = true;
    try {
      final value = await _invoke('status');
      if (_sessionId != sessionId || _disposed) return;
      if (value['state'] != ClientConnectionStatus.connected.name ||
          value['sessionId'] != sessionId ||
          value['mode'] != mode.name ||
          value['runtimeAlive'] != true ||
          value['integrationReady'] != true ||
          value['trafficVerified'] != true ||
          value['recoveryRequired'] != false) {
        throw const ClientConnectionException(
          ClientConnectionError.connectivity,
          recoveryRequired: true,
        );
      }
    } on ClientConnectionException catch (error) {
      if (_sessionId == sessionId && !_disposed) {
        _monitor?.cancel();
        _failures.add(
          ClientRuntimeFailure(
            sessionId: sessionId,
            error: error.code,
            recoveryRequired: error.recoveryRequired,
          ),
        );
      }
    } finally {
      _polling = false;
    }
  }

  @override
  Future<ClientRuntimeCleanup> disconnect() async {
    if (!_isWindows) return const ClientRuntimeCleanup(verified: true);
    _monitor?.cancel();
    final value = await _invoke('disconnect');
    final verified = _clean(value);
    if (verified) {
      _sessionId = null;
      _mode = null;
    }
    return ClientRuntimeCleanup(verified: verified);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    try {
      if (_sessionId != null) await disconnect();
    } finally {
      _disposed = true;
      _monitor?.cancel();
      await _failures.close();
    }
  }
}
