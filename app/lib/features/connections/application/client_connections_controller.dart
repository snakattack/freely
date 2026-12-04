import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/features/client_xray/application/client_xray_providers.dart';
import 'package:freely/features/connections/data/connection_profile_repository.dart';
import 'package:freely/features/connections/domain/client_connection_runtime.dart';
import 'package:freely/features/connections/domain/connection_profile.dart';

class ClientConnectionsState {
  const new({
    this.profiles = const [],
    this.loading = true,
    this.importing = false,
    this.profileError,
    this.status = ClientConnectionStatus.disconnected,
    this.profileId,
    this.profileRevision,
    this.mode = ClientConnectionMode.systemProxy,
    this.error,
    this.recoveryRequired = false,
  });

  final List<ConnectionProfileSummary> profiles;
  final bool loading;
  final bool importing;
  final ConnectionProfileError? profileError;
  final ClientConnectionStatus status;
  final String? profileId;
  final DateTime? profileRevision;
  final ClientConnectionMode mode;
  final ClientConnectionError? error;
  final bool recoveryRequired;

  bool get busy =>
      status == ClientConnectionStatus.connecting ||
      status == ClientConnectionStatus.disconnecting;

  ClientConnectionsState copyWith({
    List<ConnectionProfileSummary>? profiles,
    bool? loading,
    bool? importing,
    ConnectionProfileError? profileError,
    bool clearProfileError = false,
    ClientConnectionStatus? status,
    String? profileId,
    DateTime? profileRevision,
    bool clearProfile = false,
    ClientConnectionMode? mode,
    ClientConnectionError? error,
    bool clearError = false,
    bool? recoveryRequired,
  }) => ClientConnectionsState(
    profiles: profiles ?? this.profiles,
    loading: loading ?? this.loading,
    importing: importing ?? this.importing,
    profileError: clearProfileError ? null : profileError ?? this.profileError,
    status: status ?? this.status,
    profileId: clearProfile ? null : profileId ?? this.profileId,
    profileRevision: clearProfile
        ? null
        : profileRevision ?? this.profileRevision,
    mode: mode ?? this.mode,
    error: clearError ? null : error ?? this.error,
    recoveryRequired: recoveryRequired ?? this.recoveryRequired,
  );
}

final clientConnectionsControllerProvider =
    NotifierProvider<ClientConnectionsController, ClientConnectionsState>(
      ClientConnectionsController.new,
    );

class ClientConnectionsController extends Notifier<ClientConnectionsState> {
  static const _deadline = Duration(seconds: 30);
  int _generation = 0;
  String? _sessionId;
  ClientConnectionRuntime? _runtime;
  StreamSubscription<ClientRuntimeFailure>? _failureSubscription;
  Future<bool>? _connectPending;
  Future<bool>? _disconnectPending;
  Future<bool>? _recoveryPending;
  Future<void>? _refreshPending;
  Future<ClientRuntimeCleanup>? _cleanupPending;

  @override
  ClientConnectionsState build() {
    ref.listen(connectionProfileRepositoryProvider, (_, _) {});
    ref.onDispose(() {
      _generation++;
      unawaited(_failureSubscription?.cancel());
      final runtime = _runtime;
      if (runtime != null) unawaited(_disposeRuntime(runtime));
    });
    unawaited(
      Future<void>.microtask(() async {
        if (!ref.mounted) return;
        await recover();
        if (ref.mounted) await refresh();
      }),
    );
    return const ClientConnectionsState();
  }

  Future<void> _disposeRuntime(ClientConnectionRuntime runtime) async {
    try {
      await runtime.disconnect().timeout(_deadline);
    } on Object {
      return await runtime.dispose();
    }
    await runtime.dispose();
  }

  ClientConnectionRuntime _getRuntime() {
    final existing = _runtime;
    if (existing != null) return existing;
    final runtime = ref.read(clientConnectionRuntimeProvider);
    _runtime = runtime;
    _failureSubscription = runtime.failures.listen(
      (failure) => unawaited(_runtimeFailed(failure)),
      onError: (Object error) {
        final sessionId = _sessionId;
        if (sessionId != null) {
          unawaited(
            _runtimeFailed(
              ClientRuntimeFailure(
                sessionId: sessionId,
                error: ClientConnectionError.runtimeExited,
                recoveryRequired: true,
              ),
            ),
          );
        }
      },
      onDone: () {
        final sessionId = _sessionId;
        if (sessionId != null) {
          unawaited(
            _runtimeFailed(
              ClientRuntimeFailure(
                sessionId: sessionId,
                error: ClientConnectionError.runtimeExited,
                recoveryRequired: true,
              ),
            ),
          );
        }
      },
    );
    return runtime;
  }

  Future<void> refresh() {
    final pending = _refreshPending;
    if (pending != null) return pending;
    final operation = _refresh();
    _refreshPending = operation;
    return operation.whenComplete(() => _refreshPending = null);
  }

  Future<void> _refresh() async {
    if (!ref.mounted) return;
    state = state.copyWith(loading: true, clearProfileError: true);
    try {
      final repository = await ref.read(
        connectionProfileRepositoryProvider.future,
      );
      final profiles = await repository.list();
      if (!ref.mounted) return;
      state = state.copyWith(
        profiles: List.unmodifiable(profiles),
        loading: false,
      );
    } on ConnectionProfileException catch (error) {
      if (ref.mounted) {
        state = state.copyWith(loading: false, profileError: error.code);
      }
    } on Object {
      if (ref.mounted) {
        state = state.copyWith(
          loading: false,
          profileError: ConnectionProfileError.storage,
        );
      }
    }
  }

  Future<bool> importUri(String uri) async {
    if (!ref.mounted) return false;
    if (state.importing) return false;
    state = state.copyWith(importing: true, clearProfileError: true);
    try {
      final repository = await ref.read(
        connectionProfileRepositoryProvider.future,
      );
      await _refreshPending;
      await repository.importUri(uri);
      await refresh();
      if (!ref.mounted) return false;
      state = state.copyWith(importing: false);
      return state.profileError == null;
    } on ConnectionProfileException catch (error) {
      if (ref.mounted) {
        state = state.copyWith(importing: false, profileError: error.code);
      }
    } on Object {
      if (ref.mounted) {
        state = state.copyWith(
          importing: false,
          profileError: ConnectionProfileError.storage,
        );
      }
    }
    return false;
  }

  void selectMode(ClientConnectionMode mode) {
    if (!ref.mounted) return;
    if (state.busy ||
        state.status == ClientConnectionStatus.connected ||
        _connectPending != null ||
        _cleanupPending != null ||
        state.recoveryRequired) {
      return;
    }
    state = state.copyWith(mode: mode, clearError: true);
  }

  Future<bool> recover() {
    if (!ref.mounted) return Future.value(false);
    final pending = _recoveryPending;
    if (pending != null) return pending;
    if (_connectPending != null ||
        _disconnectPending != null ||
        _cleanupPending != null ||
        state.status == ClientConnectionStatus.connected) {
      return Future.value(false);
    }
    final operation = _recover().whenComplete(() => _recoveryPending = null);
    _recoveryPending = operation;
    return operation;
  }

  Future<bool> _recover() async {
    final generation = ++_generation;
    state = state.copyWith(
      status: ClientConnectionStatus.disconnecting,
      clearError: true,
    );
    try {
      final cleanup = await _getRuntime().recover().timeout(_deadline);
      if (!ref.mounted || generation != _generation) return false;
      if (!cleanup.verified) {
        throw const ClientConnectionException(
          ClientConnectionError.previousSession,
          recoveryRequired: true,
        );
      }
      _sessionId = null;
      state = state.copyWith(
        status: ClientConnectionStatus.disconnected,
        recoveryRequired: false,
        clearProfile: true,
        clearError: true,
      );
      return true;
    } on ClientConnectionException catch (error) {
      if (ref.mounted && generation == _generation) {
        state = state.copyWith(
          status: ClientConnectionStatus.failed,
          error: error.code,
          recoveryRequired:
              error.code != ClientConnectionError.unsupportedPlatform,
        );
      }
    } on Object {
      if (ref.mounted && generation == _generation) {
        state = state.copyWith(
          status: ClientConnectionStatus.failed,
          error: ClientConnectionError.recoveryFailed,
          recoveryRequired: true,
        );
      }
    }
    return false;
  }

  Future<bool> connect(String profileId, {ClientConnectionMode? mode}) {
    if (!ref.mounted) return Future.value(false);
    final selectedMode = mode ?? state.mode;
    final same = state.profileId == profileId && state.mode == selectedMode;
    final pending = _connectPending;
    if (pending != null) return same ? pending : Future.value(false);
    if (state.status == ClientConnectionStatus.connected) {
      return Future.value(same);
    }
    if (state.busy ||
        state.recoveryRequired ||
        _disconnectPending != null ||
        _cleanupPending != null ||
        _recoveryPending != null) {
      return Future.value(false);
    }
    final summary = state.profiles
        .where((profile) => profile.id == profileId)
        .firstOrNull;
    if (summary == null) {
      state = state.copyWith(
        status: ClientConnectionStatus.failed,
        error: ClientConnectionError.invalidProfile,
      );
      return Future.value(false);
    }
    final operation = _connect(
      summary,
      selectedMode,
    ).whenComplete(() => _connectPending = null);
    _connectPending = operation;
    return operation;
  }

  Future<bool> _connect(
    ConnectionProfileSummary summary,
    ClientConnectionMode mode,
  ) async {
    final generation = ++_generation;
    state = state.copyWith(
      status: ClientConnectionStatus.connecting,
      profileId: summary.id,
      profileRevision: summary.revision,
      mode: mode,
      clearError: true,
    );
    var startupSubmitted = false;
    var recoveryStarted = false;
    var recoveryVerified = false;
    try {
      final runtime = _getRuntime();
      recoveryStarted = true;
      final recovered = await runtime.recover().timeout(_deadline);
      if (!ref.mounted || generation != _generation) return false;
      if (!recovered.verified) {
        throw const ClientConnectionException(
          ClientConnectionError.previousSession,
          recoveryRequired: true,
        );
      }
      recoveryVerified = true;
      final repository = await ref.read(
        connectionProfileRepositoryProvider.future,
      );
      final profile = await repository.read(summary.id);
      if (!ref.mounted || generation != _generation) return false;
      if (profile.summary.revision != summary.revision) {
        throw const ClientConnectionException(
          ClientConnectionError.invalidProfile,
        );
      }
      final configuration = await ref
          .read(clientConnectionConfigBuilderProvider)
          .prepare(profile, mode)
          .timeout(_deadline);
      if (!ref.mounted || generation != _generation) return false;
      if (configuration.profileId != summary.id ||
          configuration.profileRevision != summary.revision ||
          configuration.mode != mode ||
          configuration.sessionId.isEmpty) {
        throw const ClientConnectionException(
          ClientConnectionError.outboundBuild,
        );
      }
      _sessionId = configuration.sessionId;
      startupSubmitted = true;
      final readiness = await runtime.connect(configuration).timeout(_deadline);
      if (!ref.mounted || generation != _generation) {
        final cleaned = await _cleanup(runtime);
        if (ref.mounted && !cleaned.verified) {
          state = state.copyWith(
            status: ClientConnectionStatus.failed,
            error: ClientConnectionError.recoveryFailed,
            recoveryRequired: true,
          );
        }
        return false;
      }
      if (!readiness.ready ||
          readiness.sessionId != configuration.sessionId ||
          readiness.mode != mode) {
        throw const ClientConnectionException(
          ClientConnectionError.connectivity,
        );
      }
      state = state.copyWith(
        status: ClientConnectionStatus.connected,
        clearError: true,
        recoveryRequired: false,
      );
      return true;
    } on ConnectionProfileException catch (error) {
      if (ref.mounted && generation == _generation) {
        state = state.copyWith(
          status: ClientConnectionStatus.failed,
          error: error.code == ConnectionProfileError.storage
              ? ClientConnectionError.storage
              : ClientConnectionError.invalidProfile,
        );
      }
    } on ClientConnectionException catch (error) {
      await _connectFailure(
        generation,
        error.code,
        startupSubmitted,
        error.recoveryRequired || recoveryStarted && !recoveryVerified,
      );
    } on Object {
      await _connectFailure(
        generation,
        startupSubmitted
            ? ClientConnectionError.runtimeStartup
            : recoveryStarted && !recoveryVerified
            ? ClientConnectionError.previousSession
            : ClientConnectionError.outboundBuild,
        startupSubmitted,
        recoveryStarted && !recoveryVerified,
      );
    }
    return false;
  }

  Future<void> _connectFailure(
    int generation,
    ClientConnectionError error,
    bool startupSubmitted,
    bool recoveryRequired,
  ) async {
    if (!ref.mounted || generation != _generation) return;
    state = state.copyWith(
      status: ClientConnectionStatus.failed,
      error: error,
      recoveryRequired: recoveryRequired || startupSubmitted,
    );
    final runtime = _runtime;
    if (startupSubmitted && runtime != null) {
      final cleanup = await _cleanup(runtime);
      if (!ref.mounted || generation != _generation) return;
      _sessionId = null;
      state = state.copyWith(
        status: ClientConnectionStatus.failed,
        error: error,
        recoveryRequired: !cleanup.verified,
      );
    }
  }

  Future<ClientRuntimeCleanup> _cleanup(ClientConnectionRuntime runtime) {
    final pending = _cleanupPending;
    if (pending != null) return pending;
    final operation = () async {
      try {
        return await runtime.disconnect().timeout(_deadline);
      } on Object {
        return const ClientRuntimeCleanup(verified: false);
      }
    }();
    _cleanupPending = operation;
    return operation.whenComplete(() => _cleanupPending = null);
  }

  Future<bool> disconnect() {
    if (!ref.mounted) return Future.value(false);
    final pending = _disconnectPending;
    if (pending != null) return pending;
    if (state.status == ClientConnectionStatus.disconnected &&
        _connectPending == null &&
        !state.recoveryRequired) {
      return Future.value(true);
    }
    final operation = _disconnect().whenComplete(
      () => _disconnectPending = null,
    );
    _disconnectPending = operation;
    return operation;
  }

  Future<bool> _disconnect() async {
    final generation = ++_generation;
    state = state.copyWith(
      status: ClientConnectionStatus.disconnecting,
      clearError: true,
    );
    final runtime = _runtime;
    final cleanup = runtime == null
        ? const ClientRuntimeCleanup(verified: true)
        : await _cleanup(runtime);
    if (!ref.mounted || generation != _generation) return false;
    _sessionId = null;
    state = state.copyWith(
      status: cleanup.verified
          ? ClientConnectionStatus.disconnected
          : ClientConnectionStatus.failed,
      clearProfile: cleanup.verified,
      clearError: cleanup.verified,
      error: cleanup.verified ? null : ClientConnectionError.recoveryFailed,
      recoveryRequired: !cleanup.verified,
    );
    return cleanup.verified;
  }

  Future<void> _runtimeFailed(ClientRuntimeFailure failure) async {
    if (!ref.mounted ||
        failure.sessionId != _sessionId ||
        state.status != ClientConnectionStatus.connected &&
            state.status != ClientConnectionStatus.connecting) {
      return;
    }
    final generation = ++_generation;
    state = state.copyWith(
      status: ClientConnectionStatus.failed,
      error: failure.error,
      recoveryRequired: true,
    );
    final runtime = _runtime;
    if (runtime == null) return;
    final cleanup = await _cleanup(runtime);
    if (!ref.mounted || generation != _generation) return;
    _sessionId = null;
    state = state.copyWith(
      status: ClientConnectionStatus.failed,
      error: failure.error,
      recoveryRequired: !cleanup.verified,
    );
  }
}
