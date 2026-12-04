import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/app/freely_app.dart';
import 'package:freely/app/shell/app_section.dart';
import 'package:freely/app/shell/app_section_controller.dart';
import 'package:freely/core/localization/generated/app_localizations.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/features/client_xray/application/client_xray_providers.dart';
import 'package:freely/features/connections/application/client_connections_controller.dart';
import 'package:freely/features/connections/data/connection_profile_repository.dart';
import 'package:freely/features/connections/domain/client_connection_runtime.dart';
import 'package:freely/features/connections/domain/connection_profile.dart';
import 'package:freely/features/connections/presentation/connections_screen.dart';

import 'support/fake_client_connections.dart';

Widget _screen(
  FakeClientProfileRepository repository,
  FakeClientRuntime runtime, {
  String locale = 'en',
  bool dark = false,
}) => ProviderScope(
  overrides: [
    connectionProfileRepositoryProvider.overrideWith((ref) async => repository),
    clientConnectionConfigBuilderProvider.overrideWithValue(
      FakeClientConfigBuilder(),
    ),
    clientConnectionRuntimeProvider.overrideWithValue(runtime),
  ],
  child: MaterialApp(
    locale: Locale(locale),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    theme: dark ? AppTheme.dark : AppTheme.light,
    home: const Scaffold(
      body: SingleChildScrollView(
        child: Padding(padding: EdgeInsets.all(24), child: ConnectionsScreen()),
      ),
    ),
  ),
);
Future<void> _tap(WidgetTester tester, String key) async {
  final finder = find.byKey(Key(key));
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  for (final locale in ['ru', 'en']) {
    for (final dark in [false, true]) {
      testWidgets('one-row profiles fit narrow window $locale dark=$dark', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(320, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final repository = FakeClientProfileRepository();
        repository.profiles[0] = fakeClientProfile(
          'first',
          name: 'A long safe display name ' * 10,
          address: 'a-long-safe-endpoint-name.example.com',
        );
        final runtime = FakeClientRuntime();
        await tester.pumpWidget(
          _screen(repository, runtime, locale: locale, dark: dark),
        );
        await tester.pumpAndSettle();
        final type = tester.getRect(find.byKey(const Key('clientType-first')));
        final address = tester.getRect(
          find.byKey(const Key('clientAddress-first')),
        );
        final name = tester.getRect(find.byKey(const Key('clientName-first')));
        expect(type.center.dy, closeTo(address.center.dy, 0.1));
        expect(address.center.dy, closeTo(name.center.dy, 0.1));
        expect(type.left, lessThan(address.left));
        expect(address.left, lessThan(name.left));
        expect(name.right, lessThanOrEqualTo(296));
        expect(
          tester
              .widget<Text>(find.byKey(const Key('clientName-first')))
              .overflow,
          TextOverflow.ellipsis,
        );
        expect(
          find.byTooltip(repository.profiles[0].summary.name),
          findsOneWidget,
        );
        expect(find.byKey(const Key('clientProxyCoverage')), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _tap(tester, 'connectClient-first');
        expect(find.byKey(const Key('disconnectClient-first')), findsOneWidget);
        expect(runtime.connectCalls, 1);
        await _tap(tester, 'disconnectClient-first');
        expect(find.byKey(const Key('connectClient-first')), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }
  testWidgets('mode selection explains System Proxy coverage', (tester) async {
    await tester.pumpWidget(
      _screen(FakeClientProfileRepository(), FakeClientRuntime()),
    );
    await tester.pumpAndSettle();
    await _tap(tester, 'clientConnectionMode');
    await tester.tap(find.text('TUN').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('clientProxyCoverage')), findsNothing);
    await _tap(tester, 'clientConnectionMode');
    await tester.tap(find.text('System Proxy').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('clientProxyCoverage')), findsOneWidget);
  });
  testWidgets(
    'import retains failed URI and saves only after explicit action',
    (tester) async {
      final repository = FakeClientProfileRepository()
        ..importError = ConnectionProfileError.invalidUri;
      final runtime = FakeClientRuntime();
      await tester.pumpWidget(_screen(repository, runtime));
      await tester.pumpAndSettle();
      await _tap(tester, 'openClientImport');
      await tester.enterText(
        find.byKey(const Key('clientImportUriField')),
        'synthetic sensitive import',
      );
      expect(repository.imports, 0);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('clientImportUriField')))
            .obscureText,
        isTrue,
      );
      await _tap(tester, 'submitClientImport');
      expect(find.byKey(const Key('clientImportError')), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('clientImportUriField')))
            .controller!
            .text,
        'synthetic sensitive import',
      );
      repository.importError = null;
      await _tap(tester, 'submitClientImport');
      expect(find.byKey(const Key('connectionImportDialog')), findsNothing);
      expect(find.text('Imported profile'), findsOneWidget);
      expect(find.text('synthetic sensitive import'), findsNothing);
      expect(runtime.connectCalls, 0);
    },
  );
  testWidgets('normal exit is cancelled and shows incomplete recovery', (
    tester,
  ) async {
    final repository = FakeClientProfileRepository();
    final runtime = FakeClientRuntime();
    final container = ProviderContainer(
      overrides: [
        connectionProfileRepositoryProvider.overrideWith(
          (ref) async => repository,
        ),
        clientConnectionConfigBuilderProvider.overrideWithValue(
          FakeClientConfigBuilder(),
        ),
        clientConnectionRuntimeProvider.overrideWithValue(runtime),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const FreelyApp()),
    );
    await tester.pumpAndSettle();
    expect(
      await container
          .read(clientConnectionsControllerProvider.notifier)
          .connect('first'),
      isTrue,
    );
    runtime.cleaned = false;
    expect(await tester.binding.handleRequestAppExit(), AppExitResponse.cancel);
    await tester.pumpAndSettle();
    expect(container.read(appSectionProvider), AppSection.connections);
    expect(find.byKey(const Key('clientRecoveryRequired')), findsOneWidget);
  });
  testWidgets(
    'verified client session survives navigation and detaching tears down',
    (tester) async {
      final repository = FakeClientProfileRepository();
      final runtime = FakeClientRuntime();
      final container = ProviderContainer(
        overrides: [
          connectionProfileRepositoryProvider.overrideWith(
            (ref) async => repository,
          ),
          clientConnectionConfigBuilderProvider.overrideWithValue(
            FakeClientConfigBuilder(),
          ),
          clientConnectionRuntimeProvider.overrideWithValue(runtime),
        ],
      );
      addTearDown(container.dispose);
      container.read(appSectionProvider.notifier).section =
          AppSection.connections;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const FreelyApp(),
        ),
      );
      await tester.pumpAndSettle();
      await _tap(tester, 'connectClient-first');
      expect(
        container.read(clientConnectionsControllerProvider).status,
        ClientConnectionStatus.connected,
      );
      container.read(appSectionProvider.notifier).section = AppSection.home;
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('clientProfile-first')), findsNothing);
      expect(
        container.read(clientConnectionsControllerProvider).status,
        ClientConnectionStatus.connected,
      );
      expect(runtime.disconnectCalls, 0);
      container.read(appSectionProvider.notifier).section =
          AppSection.connections;
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('disconnectClient-first')), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
      await tester.pumpAndSettle();
      expect(
        container.read(clientConnectionsControllerProvider).status,
        ClientConnectionStatus.disconnected,
      );
      expect(runtime.disconnectCalls, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    },
  );
}
