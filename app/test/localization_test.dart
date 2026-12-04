import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/app/freely_app.dart';
import 'package:freely/app/shell/app_section.dart';
import 'package:freely/app/shell/app_section_controller.dart';
import 'package:freely/core/localization/generated/app_localizations.dart';
import 'package:freely/core/localization/locale_resolution.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/core/theme/theme_controller.dart';
import 'package:freely/features/client_xray/application/client_xray_providers.dart';
import 'package:freely/features/connections/data/connection_profile_repository.dart';
import 'package:freely/features/servers/application/server_providers.dart';
import 'package:freely/features/servers/application/servers_controller.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/domain/server_repository.dart';
import 'package:freely/features/settings/application/locale_controller.dart';
import 'package:freely/features/xray_connections/application/managed_connections_controller.dart';

import 'support/empty_managed_connection_repository.dart';

import 'support/fake_client_connections.dart';

class _LocaleRepository implements ServerRepository {
  final servers = <Server>[];
  int opens = 0;
  int saves = 0;
  int closes = 0;
  Error? loadError;
  Error? saveError;
  Completer<void>? saveGate;

  Future<ServerRepository> open() async {
    opens++;
    return this;
  }

  @override
  Future<List<Server>> listServers() async {
    if (loadError case final Error error) throw error;
    return List.of(servers);
  }

  @override
  Future<Server> addServer(ServerDraft draft) async {
    saves++;
    await saveGate?.future;
    if (saveError case final Error error) throw error;
    final server = Server(
      id: saves,
      name: draft.name,
      ip: draft.ip,
      port: int.parse(draft.port),
      user: draft.user,
      authMethod: draft.authMethod,
      createdAt: DateTime.utc(2026, 10),
      updatedAt: DateTime.utc(2026, 10),
    );
    servers.insert(0, server);
    return server;
  }

  @override
  Future<ServerDraft> readServerDraft(
    int id, {
    DateTime? expectedUpdatedAt,
  }) async {
    final server = servers.firstWhere((server) => server.id == id);
    return ServerDraft(
      name: server.name,
      ip: server.ip,
      port: '${server.port}',
      user: server.user,
      authMethod: server.authMethod,
      password: server.authMethod == ServerAuthMethod.password
          ? 'fake-secret-sentinel'
          : null,
      sshPrivateKey: server.authMethod == ServerAuthMethod.ssh
          ? 'fake-secret-sentinel'
          : null,
    );
  }

  @override
  Future<Server> updateServer(int id, ServerDraft draft) async {
    final index = servers.indexWhere((server) => server.id == id);
    if (index < 0) throw const ServerNotFoundException();
    final previous = servers[index];
    final server = Server(
      id: id,
      name: draft.name,
      ip: draft.ip,
      port: int.parse(draft.port),
      user: draft.user,
      authMethod: draft.authMethod,
      createdAt: previous.createdAt,
      updatedAt: DateTime.utc(2026, 10),
    );
    servers[index] = server;
    return server;
  }

  @override
  Future<void> deleteServer(int id) async {
    servers.removeWhere((server) => server.id == id);
  }

  @override
  Future<ServerHostKey?> readHostKey(ServerEndpoint endpoint) async => null;

  @override
  Future<void> replaceHostKey({
    required int serverId,
    required DateTime expectedUpdatedAt,
    required ServerHostKey expectedHostKey,
    required ServerHostKey hostKey,
  }) async => throw UnimplementedError();

  @override
  Future<void> trustHostKey({
    required int serverId,
    required DateTime expectedUpdatedAt,
    required ServerHostKey hostKey,
  }) async {}

  @override
  Future<void> close() async => closes++;
}

Future<ProviderContainer> _mount(
  WidgetTester tester, {
  List<Locale> locales = const [Locale('ru', 'RU')],
  Size size = const Size(1440, 900),
  LocalePreference preference = LocalePreference.system,
  ThemeMode theme = ThemeMode.system,
  _LocaleRepository? repository,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.binding.platformDispatcher.localesTestValue = locales;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
  final storage = repository ?? _LocaleRepository();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        connectionProfileRepositoryProvider.overrideWith(
          (ref) async => FakeClientProfileRepository()..profiles.clear(),
        ),
        clientConnectionConfigBuilderProvider.overrideWithValue(
          FakeClientConfigBuilder(),
        ),
        clientConnectionRuntimeProvider.overrideWithValue(FakeClientRuntime()),
        managedConnectionRepositoryProvider.overrideWith(
          (ref) async => const EmptyManagedConnectionRepository(),
        ),
        serverRepositoryFactoryProvider.overrideWithValue(storage.open),
      ],
      child: const FreelyApp(),
    ),
  );
  final container = ProviderScope.containerOf(
    tester.element(find.byType(FreelyApp)),
  );
  container.read(localePreferenceProvider.notifier).preference = preference;
  container.read(themeModeProvider.notifier).mode = theme;
  await tester.pumpAndSettle();
  return container;
}

BuildContext _headerContext(WidgetTester tester) =>
    tester.element(find.byKey(const Key('appHeader')));

Future<void> _choose(WidgetTester tester, LocalePreference preference) async {
  await tester.tap(find.byKey(const Key('languageSettingsButton')));
  await tester.pumpAndSettle();
  final option = find.byKey(Key('languageOption-${preference.name}'));
  await tester.ensureVisible(option);
  await tester.tap(option);
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byKey(const Key('closeLanguageSettings')));
  await tester.tap(find.byKey(const Key('closeLanguageSettings')));
  await tester.pumpAndSettle();
}

Future<void> _openForm(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.dns_outlined).first);
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byKey(const Key('addServerButton')));
  await tester.tap(find.byKey(const Key('addServerButton')));
  await tester.pumpAndSettle();
}

Future<void> _fill(WidgetTester tester, {bool ssh = false}) async {
  await tester.enterText(
    find.byKey(const Key('serverNameField')),
    'User node Русский',
  );
  await tester.enterText(find.byKey(const Key('serverIpField')), '192.0.2.8');
  await tester.enterText(find.byKey(const Key('serverPortField')), '443');
  await tester.enterText(find.byKey(const Key('serverUserField')), 'operator');
  await tester.enterText(
    find.byKey(Key(ssh ? 'serverSshKeyField' : 'serverPasswordField')),
    'fake-secret-sentinel',
  );
}

Future<void> _submit(WidgetTester tester) async {
  await tester.ensureVisible(find.byKey(const Key('saveServerButton')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('saveServerButton')));
  await tester.pumpAndSettle();
}

String? _value(WidgetTester tester, String key) =>
    tester.widget<TextField>(find.byKey(Key(key))).controller?.text;

void main() {
  test(
    'locale resolution matches language across regions and preference order',
    () {
      const supported = AppLocalizations.supportedLocales;
      expect(
        resolveAppLocale(const [Locale('en', 'US')], supported),
        const Locale('en'),
      );
      expect(
        resolveAppLocale(const [Locale('ru', 'RU')], supported),
        const Locale('ru'),
      );
      expect(
        resolveAppLocale(const [
          Locale('de'),
          Locale('en', 'GB'),
          Locale('ru'),
        ], supported),
        const Locale('en'),
      );
      expect(
        resolveAppLocale(const [Locale('ru'), Locale('en')], supported),
        const Locale('ru'),
      );
      expect(
        resolveAppLocale(const [Locale('de'), Locale('fr')], supported),
        const Locale('ru'),
      );
      expect(resolveAppLocale(const [], supported), const Locale('ru'));
      expect(resolveAppLocale(null, supported), const Locale('ru'));
    },
  );

  test('locale preference is system initially and resets in a new scope', () {
    final container = ProviderContainer.test();
    expect(container.read(localePreferenceProvider), LocalePreference.system);
    expect(container.read(localePreferenceProvider).locale, isNull);
    container.read(localePreferenceProvider.notifier).preference =
        LocalePreference.english;
    expect(container.read(localePreferenceProvider).locale, const Locale('en'));
    container.read(localePreferenceProvider.notifier).preference =
        LocalePreference.russian;
    expect(container.read(localePreferenceProvider).locale, const Locale('ru'));
    container.read(localePreferenceProvider.notifier).preference =
        LocalePreference.system;
    expect(container.read(localePreferenceProvider).locale, isNull);
    expect(
      ProviderContainer.test().read(localePreferenceProvider),
      LocalePreference.system,
    );
  });

  testWidgets(
    'system locale follows changes and explicit selection has priority',
    (tester) async {
      final container = await _mount(
        tester,
        locales: const [Locale('de'), Locale('en', 'US')],
      );
      expect(
        Localizations.localeOf(_headerContext(tester)),
        const Locale('en'),
      );
      expect(
        MaterialLocalizations.of(_headerContext(tester)).backButtonTooltip,
        'Back',
      );
      tester.binding.platformDispatcher.localesTestValue = const [
        Locale('ru', 'RU'),
      ];
      await tester.pumpAndSettle();
      expect(
        Localizations.localeOf(_headerContext(tester)),
        const Locale('ru'),
      );
      expect(
        MaterialLocalizations.of(_headerContext(tester)).backButtonTooltip,
        'Назад',
      );
      await _choose(tester, LocalePreference.english);
      tester.binding.platformDispatcher.localesTestValue = const [Locale('de')];
      await tester.pumpAndSettle();
      expect(
        Localizations.localeOf(_headerContext(tester)),
        const Locale('en'),
      );
      await _choose(tester, LocalePreference.system);
      expect(
        Localizations.localeOf(_headerContext(tester)),
        const Locale('ru'),
      );
      expect(container.read(localePreferenceProvider), LocalePreference.system);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'new app scope restores system language after explicit selection',
    (tester) async {
      await _mount(tester, locales: const [Locale('en', 'GB')]);
      await _choose(tester, LocalePreference.russian);
      expect(
        Localizations.localeOf(_headerContext(tester)),
        const Locale('ru'),
      );
      await tester.pumpWidget(const SizedBox());
      final fresh = await _mount(tester, locales: const [Locale('en', 'GB')]);
      expect(fresh.read(localePreferenceProvider), LocalePreference.system);
      expect(
        Localizations.localeOf(_headerContext(tester)),
        const Locale('en'),
      );
    },
  );

  testWidgets(
    'English navigation and storage errors expose translated actions',
    (tester) async {
      final repository = _LocaleRepository()
        ..loadError = StateError('fake-secret-sentinel');
      await _mount(
        tester,
        locales: const [Locale('en', 'US')],
        repository: repository,
      );
      expect(find.text('Welcome to FREELY'), findsOneWidget);
      await tester.tap(find.byKey(const Key('connectionsCard')));
      await tester.pumpAndSettle();
      expect(find.text('No connections yet'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.dns_outlined).first);
      await tester.pumpAndSettle();
      expect(find.text('Could not load servers'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.textContaining('fake-secret-sentinel'), findsNothing);
      repository.loadError = null;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('No servers yet'), findsOneWidget);
      expect(repository.opens, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'locale changes retain validation codes, fields, authorization and theme',
    (tester) async {
      final repository = _LocaleRepository();
      final container = await _mount(
        tester,
        repository: repository,
        theme: ThemeMode.dark,
      );
      await _openForm(tester);
      await tester.tap(find.text('SSH-ключ'));
      await tester.pumpAndSettle();
      await _fill(tester, ssh: true);
      await tester.enterText(find.byKey(const Key('serverPortField')), '0');
      await _submit(tester);
      expect(find.text('Укажите порт от 1 до 65535'), findsOneWidget);
      await _choose(tester, LocalePreference.english);
      expect(find.text('Enter a port from 1 to 65535'), findsOneWidget);
      expect(find.text('Укажите порт от 1 до 65535'), findsNothing);
      expect(find.text('SSH private key'), findsOneWidget);
      expect(_value(tester, 'serverNameField'), 'User node Русский');
      expect(_value(tester, 'serverPortField'), '0');
      expect(_value(tester, 'serverSshKeyField'), 'fake-secret-sentinel');
      expect(container.read(themeModeProvider), ThemeMode.dark);
      expect(container.read(appSectionProvider), AppSection.servers);
      expect(repository.opens, 1);
      expect(repository.saves, 0);
      await _choose(tester, LocalePreference.russian);
      expect(find.text('Укажите порт от 1 до 65535'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'English form validates every field and safely handles save failure',
    (tester) async {
      final repository = _LocaleRepository()
        ..saveError = StateError('fake-secret-sentinel');
      await _mount(
        tester,
        preference: LocalePreference.english,
        repository: repository,
      );
      await _openForm(tester);
      await _submit(tester);
      for (final message in [
        'Enter a server name',
        'Enter a valid IP address',
        'Enter a port from 1 to 65535',
        'Enter a username',
        'Enter a password',
      ]) {
        expect(find.text(message), findsOneWidget);
      }
      await _fill(tester);
      await _submit(tester);
      expect(
        find.text('Could not save the server. Please try again.'),
        findsOneWidget,
      );
      expect(_value(tester, 'serverPasswordField'), 'fake-secret-sentinel');
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('serverPasswordField')))
            .obscureText,
        isTrue,
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              widget.data?.contains('fake-secret-sentinel') == true,
        ),
        findsNothing,
      );
      expect(repository.saves, 1);
      expect(tester.takeException(), isNull);
    },
  );

  for (final fails in [false, true]) {
    testWidgets(
      'locale and theme changes preserve a single pending save: failure=$fails',
      (tester) async {
        final repository = _LocaleRepository()
          ..saveGate = Completer<void>()
          ..saveError = fails ? StateError('fake-secret-sentinel') : null;
        final container = await _mount(tester, repository: repository);
        await _openForm(tester);
        await _fill(tester);
        await _submit(tester);
        expect(
          container.read(serversControllerProvider).asData?.value.saving,
          isTrue,
        );
        await _choose(tester, LocalePreference.english);
        await tester.tap(find.byTooltip('Use dark theme'));
        await tester.pumpAndSettle();
        expect(_value(tester, 'serverPasswordField'), 'fake-secret-sentinel');
        expect(repository.opens, 1);
        expect(repository.saves, 1);
        expect(repository.closes, 0);
        repository.saveGate!.complete();
        await tester.pumpAndSettle();
        if (fails) {
          expect(
            find.text('Could not save the server. Please try again.'),
            findsOneWidget,
          );
          expect(_value(tester, 'serverNameField'), 'User node Русский');
        } else {
          expect(find.byKey(const Key('addServerScreen')), findsNothing);
          expect(find.text('User node Русский'), findsOneWidget);
          expect(find.text('operator · Password'), findsOneWidget);
          expect(find.text('fake-secret-sentinel'), findsNothing);
        }
        expect(container.read(themeModeProvider), ThemeMode.dark);
        expect(repository.opens, 1);
        expect(repository.saves, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final themeMode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('language dialog follows Freely palette ${themeMode.name}', (
      tester,
    ) async {
      await _mount(tester, theme: themeMode);
      await tester.tap(find.byKey(const Key('languageSettingsButton')));
      await tester.pumpAndSettle();
      final dialogFinder = find.byKey(const Key('languageSettingsDialog'));
      final theme = Theme.of(tester.element(dialogFinder));
      final palette = theme.extension<AppPalette>()!;
      final dialog = tester.widget<AlertDialog>(dialogFinder);
      expect(dialog.backgroundColor, palette.surface);
      expect(dialog.surfaceTintColor, Colors.transparent);
      final dialogShape = dialog.shape! as RoundedRectangleBorder;
      expect(dialogShape.side.color, palette.border);
      expect(dialogShape.borderRadius, BorderRadius.circular(12));
      final title = dialog.title! as Text;
      expect(title.style?.color, theme.colorScheme.onSurface);

      Material optionSurface(LocalePreference preference) =>
          tester.widget<Material>(
            find
                .ancestor(
                  of: find.byKey(Key('languageOption-${preference.name}')),
                  matching: find.byType(Material),
                )
                .first,
          );
      expect(
        optionSurface(LocalePreference.system).color,
        palette.greenSurface,
      );
      expect(optionSurface(LocalePreference.english).color, palette.raised);
      final radio = tester.widget<RadioListTile<LocalePreference>>(
        find.byKey(const Key('languageOption-system')),
      );
      expect(radio.fillColor?.resolve({WidgetState.selected}), palette.green);
      expect(radio.fillColor?.resolve({}), palette.mutedText);
      final close = tester.widget<FilledButton>(
        find.byKey(const Key('closeLanguageSettings')),
      );
      expect(close.style?.foregroundColor?.resolve({}), Colors.white);
      final buttonColor = close.style!.backgroundColor!.resolve({})!;
      expect(
        1.05 / (buttonColor.computeLuminance() + 0.05),
        greaterThanOrEqualTo(4.5),
      );
      final buttonShape =
          close.style!.shape!.resolve({})! as RoundedRectangleBorder;
      expect(buttonShape.borderRadius, BorderRadius.circular(8));

      await tester.tap(find.byKey(const Key('languageOption-english')));
      await tester.pumpAndSettle();
      expect(
        optionSurface(LocalePreference.english).color,
        palette.greenSurface,
      );
      expect(optionSurface(LocalePreference.system).color, palette.raised);
      expect(tester.takeException(), isNull);
    });
  }

  const dimensions = [
    Size(320, 568),
    Size(390, 844),
    Size(800, 900),
    Size(1440, 900),
    Size(1920, 900),
    Size(390, 420),
    Size(800, 220),
    Size(1440, 220),
  ];
  for (final preference in [
    LocalePreference.russian,
    LocalePreference.english,
  ]) {
    for (final theme in [ThemeMode.light, ThemeMode.dark]) {
      for (final size in dimensions) {
        testWidgets('localized layout ${preference.name} ${theme.name} '
            '${size.width}x${size.height}', (tester) async {
          await _mount(
            tester,
            size: size,
            preference: preference,
            theme: theme,
          );
          expect(
            find.byKey(const Key('languageSettingsButton')),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const Key('languageSettingsButton')));
          await tester.pumpAndSettle();
          expect(find.text('Русский'), findsOneWidget);
          expect(find.text('English'), findsOneWidget);
          final group = tester.widget<RadioGroup<LocalePreference>>(
            find.byType(RadioGroup<LocalePreference>),
          );
          expect(group.groupValue, preference);
          await tester.ensureVisible(
            find.byKey(const Key('closeLanguageSettings')),
          );
          await tester.tap(find.byKey(const Key('closeLanguageSettings')));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.byKey(const Key('connectionsCard')));
          await tester.tap(find.byKey(const Key('connectionsCard')));
          await tester.pumpAndSettle();
          expect(
            find.text(
              preference == LocalePreference.english
                  ? 'No connections yet'
                  : 'Подключений пока нет',
            ),
            findsOneWidget,
          );
          await _openForm(tester);
          expect(find.byKey(const Key('serverNameField')), findsOneWidget);
          await tester.ensureVisible(find.byKey(const Key('saveServerButton')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('saveServerButton')).hitTestable(),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
