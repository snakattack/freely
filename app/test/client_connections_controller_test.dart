import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/features/client_xray/application/client_xray_providers.dart';
import 'package:freely/features/connections/application/client_connections_controller.dart';
import 'package:freely/features/connections/data/connection_profile_repository.dart';
import 'package:freely/features/connections/domain/client_connection_runtime.dart';
import 'package:freely/features/connections/domain/connection_profile.dart';

import 'support/fake_client_connections.dart';

Future<void> _until(bool Function() condition) async {
  for (var index = 0; index < 20 && !condition(); index++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(condition(), isTrue);
}

void main() {
  late FakeClientProfileRepository repository;
  late FakeClientConfigBuilder builder;
  late FakeClientRuntime runtime;
  late ProviderContainer container;
  late ClientConnectionsController controller;
  Future<void> initialize() async {
    controller = container.read(clientConnectionsControllerProvider.notifier);
    await controller.recover();
    await controller.refresh();
  }

  setUp(() {
    repository = FakeClientProfileRepository();
    builder = FakeClientConfigBuilder();
    runtime = FakeClientRuntime();
    container = ProviderContainer(
      overrides: [
        connectionProfileRepositoryProvider.overrideWith(
          (ref) async => repository,
        ),
        clientConnectionConfigBuilderProvider.overrideWithValue(builder),
        clientConnectionRuntimeProvider.overrideWithValue(runtime),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    await Future<void>.delayed(Duration.zero);
  });

  test(
    'same connect coalesces while another profile or mode is rejected',
    () async {
      await initialize();
      runtime.connectGate = Completer();
      final first = controller.connect('first');
      final repeated = controller.connect('first');
      expect(identical(first, repeated), isTrue);
      expect(await controller.connect('second'), isFalse);
      expect(
        await controller.connect('first', mode: ClientConnectionMode.tun),
        isFalse,
      );
      await _until(() => runtime.connectCalls == 1);
      expect(builder.prepares, 1);
      runtime.connectGate!.complete(runtime.readiness());
      expect(await first, isTrue);
      expect(
        container.read(clientConnectionsControllerProvider).status,
        ClientConnectionStatus.connected,
      );
      expect(await controller.connect('first'), isTrue);
      expect(await controller.connect('second'), isFalse);
      expect(runtime.connectCalls, 1);
      expect(await controller.disconnect(), isTrue);
      expect(await controller.disconnect(), isTrue);
      expect(runtime.disconnectCalls, 1);
    },
  );

  for (final missing in [
    'runtime',
    'integration',
    'traffic',
    'session',
    'mode',
  ]) {
    test('connected requires matching $missing proof', () async {
      await initialize();
      runtime
        ..runtimeAlive = missing != 'runtime'
        ..integrationReady = missing != 'integration'
        ..trafficVerified = missing != 'traffic';
      if (missing == 'session') runtime.wrongSession = 'foreign-session';
      if (missing == 'mode') runtime.wrongMode = ClientConnectionMode.tun;
      expect(await controller.connect('first'), isFalse);
      final state = container.read(clientConnectionsControllerProvider);
      expect(state.status, ClientConnectionStatus.failed);
      expect(state.error, ClientConnectionError.connectivity);
      expect(state.recoveryRequired, isFalse);
      expect(runtime.disconnectCalls, 1);
    });
  }

  test(
    'disconnect cancels connecting and late readiness cannot activate it',
    () async {
      await initialize();
      runtime.connectGate = Completer();
      final startup = controller.connect('first');
      await _until(() => runtime.connectCalls == 1);
      runtime.cleanupGate = Completer();
      final first = controller.disconnect();
      final repeated = controller.disconnect();
      expect(identical(first, repeated), isTrue);
      expect(
        container.read(clientConnectionsControllerProvider).status,
        ClientConnectionStatus.disconnecting,
      );
      runtime.cleanupGate!.complete(const ClientRuntimeCleanup(verified: true));
      expect(await first, isTrue);
      runtime.cleanupGate = null;
      expect(await controller.connect('second'), isFalse);
      runtime.connectGate!.complete(runtime.readiness());
      expect(await startup, isFalse);
      expect(
        container.read(clientConnectionsControllerProvider).status,
        ClientConnectionStatus.disconnected,
      );
      expect(runtime.connectCalls, 1);
      expect(runtime.disconnectCalls, 2);
    },
  );

  test(
    'cancellation during preparation never submits runtime startup',
    () async {
      await initialize();
      builder.gate = Completer();
      final startup = controller.connect('first');
      await _until(() => builder.prepares == 1);
      expect(await controller.disconnect(), isTrue);
      builder.gate!.complete();
      expect(await startup, isFalse);
      expect(runtime.connectCalls, 0);
      expect(
        container.read(clientConnectionsControllerProvider).status,
        ClientConnectionStatus.disconnected,
      );
    },
  );

  test(
    'previous recovery blocks startup until restoration is verified',
    () async {
      runtime.recovered = false;
      await initialize();
      final blocked = container.read(clientConnectionsControllerProvider);
      expect(blocked.status, ClientConnectionStatus.failed);
      expect(blocked.recoveryRequired, isTrue);
      expect(await controller.connect('first'), isFalse);
      expect(runtime.connectCalls, 0);
      runtime.recovered = true;
      expect(await controller.recover(), isTrue);
      expect(await controller.connect('first'), isTrue);
    },
  );

  test(
    'unverified recovery exception blocks startup even without error flag',
    () async {
      await initialize();
      runtime.recoverError = ClientConnectionError.routing;
      expect(await controller.connect('first'), isFalse);
      expect(
        container.read(clientConnectionsControllerProvider).recoveryRequired,
        isTrue,
      );
      expect(builder.prepares, 0);
      expect(runtime.connectCalls, 0);
    },
  );
  testWidgets('startup watchdog tears down without accepting late readiness', (
    tester,
  ) async {
    await initialize();
    runtime.connectGate = Completer();
    final startup = controller.connect('first');
    await tester.pump();
    expect(runtime.connectCalls, 1);
    await tester.pump(const Duration(seconds: 31));
    expect(await startup, isFalse);
    expect(runtime.disconnectCalls, 1);
    runtime.connectGate!.complete(runtime.readiness());
    await tester.pump();
    expect(
      container.read(clientConnectionsControllerProvider).status,
      ClientConnectionStatus.failed,
    );
    expect(
      container.read(clientConnectionsControllerProvider).error,
      ClientConnectionError.runtimeStartup,
    );
  });
  testWidgets('cleanup watchdog preserves recovery blocker', (tester) async {
    await initialize();
    expect(await controller.connect('first'), isTrue);
    runtime.cleanupGate = Completer();
    final cleanup = controller.disconnect();
    await tester.pump();
    await tester.pump(const Duration(seconds: 31));
    expect(await cleanup, isFalse);
    expect(
      container.read(clientConnectionsControllerProvider).recoveryRequired,
      isTrue,
    );
    expect(await controller.connect('second'), isFalse);
    runtime.cleanupGate!.complete(const ClientRuntimeCleanup(verified: true));
    await tester.pump();
    expect(
      container.read(clientConnectionsControllerProvider).recoveryRequired,
      isTrue,
    );
    runtime.cleanupGate = null;
    expect(await controller.recover(), isTrue);
  });
  test(
    'failure leaves connected immediately and unresolved cleanup blocks reuse',
    () async {
      await initialize();
      expect(await controller.connect('first'), isTrue);
      runtime.cleanupGate = Completer();
      runtime.events.add(
        ClientRuntimeFailure(
          sessionId: runtime.configuration!.sessionId,
          error: ClientConnectionError.routing,
          recoveryRequired: true,
        ),
      );
      final failed = container.read(clientConnectionsControllerProvider);
      expect(failed.status, ClientConnectionStatus.failed);
      expect(failed.recoveryRequired, isTrue);
      expect(await controller.connect('second'), isFalse);
      runtime.cleanupGate!.complete(
        const ClientRuntimeCleanup(verified: false),
      );
      await _until(() => runtime.disconnectCalls == 1);
      await Future<void>.delayed(Duration.zero);
      expect(
        container.read(clientConnectionsControllerProvider).recoveryRequired,
        isTrue,
      );
      runtime.cleanupGate = null;
      expect(await controller.recover(), isTrue);
      expect(
        container.read(clientConnectionsControllerProvider).status,
        ClientConnectionStatus.disconnected,
      );
    },
  );

  test(
    'lost runtime monitoring triggers cleanup rather than retaining connected',
    () async {
      await initialize();
      expect(await controller.connect('first'), isTrue);
      await runtime.events.close();
      await _until(() => runtime.disconnectCalls == 1);
      final failed = container.read(clientConnectionsControllerProvider);
      expect(failed.status, ClientConnectionStatus.failed);
      expect(failed.error, ClientConnectionError.runtimeExited);
    },
  );

  test('profile and adapter failures never start a runtime', () async {
    await initialize();
    repository.readError = ConnectionProfileError.storage;
    expect(await controller.connect('first'), isFalse);
    expect(
      container.read(clientConnectionsControllerProvider).error,
      ClientConnectionError.storage,
    );
    expect(runtime.connectCalls, 0);
    repository.readError = null;
    builder.error = ClientConnectionError.unsupportedProfile;
    expect(await controller.connect('first'), isFalse);
    expect(
      container.read(clientConnectionsControllerProvider).error,
      ClientConnectionError.unsupportedProfile,
    );
    expect(runtime.connectCalls, 0);
  });

  test(
    'explicit import saves summaries without startup or mode activation',
    () async {
      await initialize();
      expect(await controller.importUri('synthetic import'), isTrue);
      expect(
        container.read(clientConnectionsControllerProvider).profiles,
        hasLength(3),
      );
      expect(runtime.connectCalls, 0);
      expect(builder.prepares, 0);
      expect(repository.reads, 0);
    },
  );
}
