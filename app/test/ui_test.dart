import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/app/freely_app.dart';
import 'package:freely/core/widgets/empty_state.dart';
import 'package:freely/features/client_xray/application/client_xray_providers.dart';
import 'package:freely/features/connections/data/connection_profile_repository.dart';
import 'package:freely/features/servers/application/server_providers.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/domain/server_repository.dart';

import 'support/fake_client_connections.dart';

class _FakeServerRepository implements ServerRepository {
  final servers = <Server>[];
  ServerDraft? lastDraft;
  bool failLoad = false;
  bool failSave = false;
  Error? saveError;
  Completer<void>? loadGate;
  Completer<void>? saveGate;
  int closeCalls = 0;

  @override
  Future<List<Server>> listServers() async {
    await loadGate?.future;
    if (failLoad) throw const ServerStorageException();
    return List.of(servers);
  }

  @override
  Future<Server> addServer(ServerDraft draft) async {
    lastDraft = draft;
    await saveGate?.future;
    if (saveError case final Error error) throw error;
    if (failSave) throw const ServerStorageException();
    final now = DateTime.utc(2026, 9, 30, 12);
    final server = Server(
      id: servers.length + 1,
      name: draft.name.trim(),
      ip: draft.ip.trim(),
      port: int.parse(draft.port.trim()),
      user: draft.user.trim(),
      authMethod: draft.authMethod,
      createdAt: now,
      updatedAt: now,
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
  Future<void> close() async {
    closeCalls++;
  }
}

void main() {
  const valueMessage =
      'Freely объединяет управление серверами и VPN-подключениями: '
      'меньше переключений между инструментами и быстрее доступ '
      'к нужному.';

  Future<void> setSize(
    WidgetTester tester,
    Size size, {
    _FakeServerRepository? repository,
    ServerRepositoryFactory? repositoryFactory,
  }) async {
    tester.binding.platformDispatcher.localesTestValue = [const Locale('ru')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          serverRepositoryFactoryProvider.overrideWithValue(
            repositoryFactory ??
                () async => repository ?? _FakeServerRepository(),
          ),
          connectionProfileRepositoryProvider.overrideWith(
            (ref) async => FakeClientProfileRepository()..profiles.clear(),
          ),
          clientConnectionConfigBuilderProvider.overrideWithValue(
            FakeClientConfigBuilder(),
          ),
          clientConnectionRuntimeProvider.overrideWithValue(
            FakeClientRuntime(),
          ),
        ],
        child: const FreelyApp(),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder card(String name) => find.byKey(Key('${name}Card'));

  Finder brand() => find.descendant(
    of: find.byKey(const Key('appHeader')),
    matching: find.text('FREELY'),
  );

  void expectHomeWithoutHeading() {
    expect(brand(), findsOneWidget);
    expect(find.byKey(const Key('sectionHeading')), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const Key('homeContent')),
        matching: find.text('Главная'),
      ),
      findsNothing,
    );
  }

  void expectHeaderAndHeading(WidgetTester tester, String title) {
    final header = find.byKey(const Key('appHeader'));
    final heading = find.byKey(const Key('sectionHeading'));
    expect(brand(), findsOneWidget);
    expect(
      find.descendant(of: header, matching: find.text(title)),
      findsNothing,
    );
    expect(tester.widget<Text>(heading).data, title);
    expect(
      tester.getTopLeft(heading).dx,
      closeTo(tester.getTopLeft(brand()).dx, 0.1),
    );
    expect(
      tester.getTopLeft(heading).dy,
      greaterThan(tester.getBottomLeft(header).dy),
    );
  }

  testWidgets('desktop shows separated sidebar and centered home content', (
    tester,
  ) async {
    await setSize(tester, const Size(1440, 900));

    expectHomeWithoutHeading();
    expect(find.text('Добро пожаловать в FREELY'), findsOneWidget);
    expect(find.text('Ваши VPN-подключения к серверам'), findsOneWidget);
    expect(find.text('Серверы для VPN и их параметры'), findsOneWidget);
    expect(
      find.text(
        'Управляйте VPN-серверами и подключениями к ним в одном месте.',
      ),
      findsOneWidget,
    );
    expect(find.text(valueMessage), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(NavigationRail), findsNothing);
    final sidebar = tester.widget<Container>(
      find.byKey(const Key('desktopSidebar')),
    );
    final sidebarBorder =
        (sidebar.decoration! as BoxDecoration).border! as Border;
    expect(sidebarBorder.right.width, greaterThan(0));
    expect(
      find.descendant(
        of: find.byKey(const Key('desktopSidebar')),
        matching: find.text('FREELY'),
      ),
      findsNothing,
    );
    expect(
      tester.getTopLeft(card('connections')).dy,
      tester.getTopLeft(card('servers')).dy,
    );
    final home = tester.getRect(find.byKey(const Key('homeContent')));
    final headerBottom = tester
        .getBottomLeft(find.byKey(const Key('appHeader')))
        .dy;
    expect(home.center.dy, closeTo((headerBottom + 900) / 2, 1));
    expect(home.center.dx, closeTo((260 + 1440) / 2, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('home stays centered at another desktop size', (tester) async {
    await setSize(tester, const Size(1280, 720));

    final home = tester.getRect(find.byKey(const Key('homeContent')));
    final headerBottom = tester
        .getBottomLeft(find.byKey(const Key('appHeader')))
        .dy;
    expect(home.center.dy, closeTo((headerBottom + 720) / 2, 1));
    expect(home.center.dx, closeTo((260 + 1280) / 2, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('cards navigate to sections with headings in the body', (
    tester,
  ) async {
    await setSize(tester, const Size(1440, 900));

    await tester.tap(card('connections'));
    await tester.pumpAndSettle();
    expectHeaderAndHeading(tester, 'Подключения');
    expect(find.text('Подключений пока нет'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);

    await tester.tap(find.text('Главная').first);
    await tester.pumpAndSettle();
    await tester.tap(card('servers'));
    await tester.pumpAndSettle();
    expectHeaderAndHeading(tester, 'Серверы');
    expect(find.text('Серверов пока нет'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tablet uses rail and keeps content reachable', (tester) async {
    await setSize(tester, const Size(800, 900));

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expectHomeWithoutHeading();
    expect(find.text('Ваши VPN-подключения к серверам'), findsOneWidget);
    expect(find.text('Серверы для VPN и их параметры'), findsOneWidget);
    expect(find.text(valueMessage), findsOneWidget);
    expect(
      tester.getTopLeft(card('servers')).dy,
      greaterThan(tester.getTopLeft(card('connections')).dy),
    );
    await tester.tap(find.byIcon(Icons.dns_outlined));
    await tester.pumpAndSettle();
    expectHeaderAndHeading(tester, 'Серверы');
    expect(find.text('Серверов пока нет'), findsOneWidget);
    expect(
      tester.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex,
      2,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile stacks cards and uses bottom navigation', (tester) async {
    await setSize(tester, const Size(390, 844));

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expectHomeWithoutHeading();
    expect(find.text('Ваши VPN-подключения к серверам'), findsOneWidget);
    expect(find.text('Серверы для VPN и их параметры'), findsOneWidget);
    expect(find.text(valueMessage), findsOneWidget);
    expect(
      tester.getTopLeft(card('servers')).dy,
      greaterThan(tester.getTopLeft(card('connections')).dy),
    );
    await tester.tap(find.text('Подключения').last);
    await tester.pumpAndSettle();
    expectHeaderAndHeading(tester, 'Подключения');
    expect(find.text('Подключений пока нет'), findsOneWidget);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      1,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('short desktop can scroll home and sidebar', (tester) async {
    await setSize(tester, const Size(1440, 220));
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(card('servers'));
    await tester.pumpAndSettle();
    expect(tester.getBottomRight(card('servers')).dy, lessThanOrEqualTo(220));
    await tester.drag(
      find.byKey(const Key('desktopNavigationScroll')),
      const Offset(0, -220),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Серверы').first);
    await tester.pumpAndSettle();
    expectHeaderAndHeading(tester, 'Серверы');
    expect(tester.takeException(), isNull);
  });

  testWidgets('short tablet rail scrolls to every section', (tester) async {
    await setSize(tester, const Size(800, 220));
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(NavigationRail), const Offset(0, -220));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.dns_outlined));
    await tester.pumpAndSettle();
    expectHeaderAndHeading(tester, 'Серверы');
    expect(tester.takeException(), isNull);
  });

  testWidgets('short mobile can scroll to both cards', (tester) async {
    await setSize(tester, const Size(390, 420));
    await tester.ensureVisible(find.text(valueMessage));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(card('servers'));
    await tester.pumpAndSettle();
    expect(tester.getBottomRight(card('servers')).dy, lessThanOrEqualTo(420));
    await tester.tap(card('servers'));
    await tester.pumpAndSettle();
    expectHeaderAndHeading(tester, 'Серверы');
    expect(tester.takeException(), isNull);
  });

  for (final size in [
    const Size(390, 844),
    const Size(800, 900),
    const Size(1440, 900),
    const Size(1920, 900),
  ]) {
    testWidgets('section headings align with brand at ${size.width}px', (
      tester,
    ) async {
      await setSize(tester, size);
      expectHomeWithoutHeading();

      await tester.tap(card('connections'));
      await tester.pumpAndSettle();
      expectHeaderAndHeading(tester, 'Подключения');

      await tester.tap(
        size.width >= 600 && size.width < 1024
            ? find.byIcon(Icons.dns_outlined)
            : find.text('Серверы').last,
      );
      await tester.pumpAndSettle();
      expectHeaderAndHeading(tester, 'Серверы');
      expect(tester.takeException(), isNull);
    });
  }

  for (final width in [320.0, 800.0, 1440.0, 1920.0]) {
    testWidgets('main body fills available width at $width pixels', (
      tester,
    ) async {
      final repository = _FakeServerRepository();
      final now = DateTime.utc(2026, 10);
      repository.servers.add(
        Server(
          id: 1,
          name: 'Width test server',
          ip: '192.0.2.10',
          port: 443,
          user: 'operator',
          authMethod: ServerAuthMethod.password,
          createdAt: now,
          updatedAt: now,
        ),
      );
      await setSize(tester, Size(width, 900), repository: repository);
      final body = tester.getRect(find.byKey(const Key('appHeader')));
      final homePadding = width < 600 ? 20.0 : 40.0;

      void expectContentBounds(Finder finder, double padding) {
        final content = tester.getRect(finder);
        expect(content.left, closeTo(body.left + padding, 0.1));
        expect(content.right, closeTo(body.right - padding, 0.1));
      }

      expectContentBounds(find.byKey(const Key('homeContent')), homePadding);
      expectContentBounds(
        find
            .ancestor(
              of: find.text(valueMessage),
              matching: find.byType(Container),
            )
            .first,
        homePadding,
      );
      final connectionsCard = tester.getRect(card('connections'));
      final serversCard = tester.getRect(card('servers'));
      if (width < 1440) {
        expectContentBounds(card('connections'), homePadding);
        expectContentBounds(card('servers'), homePadding);
        expect(serversCard.top, greaterThan(connectionsCard.bottom));
      } else {
        expect(connectionsCard.left, closeTo(body.left + homePadding, 0.1));
        expect(serversCard.right, closeTo(body.right - homePadding, 0.1));
        expect(serversCard.left - connectionsCard.right, closeTo(24, 0.1));
        expect(connectionsCard.width, closeTo(serversCard.width, 0.1));
      }
      await tester.ensureVisible(card('connections'));
      await tester.tap(card('connections'));
      await tester.pumpAndSettle();
      expectContentBounds(find.byKey(const Key('sectionHeading')), 24);
      expectContentBounds(find.byType(EmptyState), 24);

      await tester.tap(find.byIcon(Icons.dns_outlined).first);
      await tester.pumpAndSettle();
      expectContentBounds(find.byKey(const Key('serverCard-1')), 24);
      await tester.ensureVisible(find.byKey(const Key('addServerButton')));
      await tester.tap(find.byKey(const Key('addServerButton')));
      await tester.pumpAndSettle();
      expectContentBounds(find.byKey(const Key('addServerScreen')), 24);
      final panelFinder = find.byKey(const Key('serverFormPanel'));
      expectContentBounds(panelFinder, 24);
      final panel = tester.getRect(panelFinder);
      final field = tester.getRect(find.byKey(const Key('serverNameField')));
      final fieldInset = width < 600 ? 19.0 : 29.0;
      expect(field.left, closeTo(panel.left + fieldInset, 0.1));
      expect(field.right, closeTo(panel.right - fieldInset, 0.1));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('theme follows system, highlights selection, and uses Inter', (
    tester,
  ) async {
    tester.binding.platformDispatcher.platformBrightnessTestValue =
        Brightness.dark;
    addTearDown(
      tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
    );
    await setSize(tester, const Size(1440, 900));

    void expectSelected(String tooltip, Brightness brightness) {
      final theme = Theme.of(tester.element(brand()));
      final selected = tester.widget<IconButton>(
        find.ancestor(
          of: find.byIcon(
            tooltip == 'Включить тёмную тему'
                ? Icons.dark_mode_rounded
                : Icons.light_mode_rounded,
          ),
          matching: find.byType(IconButton),
        ),
      );
      final header = tester.widget<Container>(
        find.byKey(const Key('appHeader')),
      );
      final sidebar = tester.widget<Container>(
        find.byKey(const Key('desktopSidebar')),
      );
      final headerColor = (header.decoration! as BoxDecoration).color;
      final sidebarDecoration = sidebar.decoration! as BoxDecoration;
      final sidebarBorder = sidebarDecoration.border! as Border;
      expect(theme.brightness, brightness);
      expect(theme.textTheme.bodyMedium?.fontFamily, 'Inter');
      expect(selected.style!.backgroundColor!.resolve({}), isNot(headerColor));
      expect(selected.style!.side!.resolve({})!.width, greaterThan(0));
      expect(sidebarBorder.right.color, isNot(sidebarDecoration.color));
    }

    final font = await rootBundle.load('assets/fonts/InterVariable.ttf');
    expect(font.lengthInBytes, greaterThan(0));
    expectSelected('Включить тёмную тему', Brightness.dark);
    await tester.tap(find.byIcon(Icons.link_outlined));
    await tester.pumpAndSettle();
    expectHeaderAndHeading(tester, 'Подключения');
    await tester.tap(find.byTooltip('Включить светлую тему'));
    await tester.pumpAndSettle();
    expectSelected('Включить светлую тему', Brightness.light);
    expectHeaderAndHeading(tester, 'Подключения');
    await tester.tap(find.byTooltip('Включить тёмную тему'));
    await tester.pumpAndSettle();
    expectSelected('Включить тёмную тему', Brightness.dark);
    await tester.tap(find.text('Серверы').first);
    await tester.pumpAndSettle();
    final action = tester.widget<FilledButton>(
      find.byKey(const Key('addServerButton')),
    );
    final actionColor = action.style!.backgroundColor!.resolve({})!;
    expect(action.style!.foregroundColor!.resolve({}), Colors.white);
    expect(1.05 / (actionColor.computeLuminance() + 0.05), greaterThan(4.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'desktop adds a validated password server without secret in list',
    (tester) async {
      final repository = _FakeServerRepository();
      await setSize(tester, const Size(1440, 900), repository: repository);
      await tester.tap(card('servers'));
      await tester.pumpAndSettle();
      final heading = find.byKey(const Key('sectionHeading'));
      final addButton = find.byKey(const Key('addServerButton'));
      expect(
        tester.getTopLeft(addButton).dx,
        greaterThan(tester.getTopRight(heading).dx),
      );
      final addStyle = tester.widget<FilledButton>(addButton).style!;
      final addColor = addStyle.backgroundColor!.resolve({})!;
      expect(addStyle.foregroundColor!.resolve({}), Colors.white);
      expect(1.05 / (addColor.computeLuminance() + 0.05), greaterThan(4.5));
      expect(
        (addStyle.shape!.resolve({})! as RoundedRectangleBorder).borderRadius,
        BorderRadius.circular(8),
      );
      await tester.tap(addButton);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('addServerScreen')), findsOneWidget);
      expect(find.byKey(const Key('serverFormPanel')), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byKey(const Key('sectionHeading')), findsNothing);
      expect(find.byKey(const Key('appHeader')), findsOneWidget);
      expect(
        tester.getTopLeft(find.byKey(const Key('serverIpField'))).dy,
        tester.getTopLeft(find.byKey(const Key('serverPortField'))).dy,
      );
      await tester.tap(find.byKey(const Key('saveServerButton')));
      await tester.pumpAndSettle();
      expect(find.text('Укажите название сервера'), findsOneWidget);
      expect(find.text('Укажите корректный IP-адрес'), findsOneWidget);
      expect(find.text('Укажите порт от 1 до 65535'), findsOneWidget);
      expect(find.text('Укажите имя пользователя'), findsOneWidget);
      expect(find.text('Укажите пароль'), findsOneWidget);
      expect(repository.servers, isEmpty);
      await tester.ensureVisible(find.text('Отмена'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(repository.servers, isEmpty);
      expect(find.byKey(const Key('addServerScreen')), findsNothing);

      await tester.tap(addButton);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('serverNameField')),
        'VPN node',
      );
      await tester.enterText(
        find.byKey(const Key('serverIpField')),
        '192.0.2.10',
      );
      await tester.enterText(find.byKey(const Key('serverPortField')), '443');
      await tester.enterText(
        find.byKey(const Key('serverUserField')),
        'operator',
      );
      await tester.enterText(
        find.byKey(const Key('serverPasswordField')),
        'fake-password-sentinel',
      );
      await tester.ensureVisible(find.byKey(const Key('saveServerButton')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('saveServerButton')));
      await tester.pumpAndSettle();
      expect(repository.servers, hasLength(1));
      expect(find.text('VPN node'), findsOneWidget);
      expect(find.text('192.0.2.10:443'), findsOneWidget);
      expect(find.text('operator · Пароль'), findsOneWidget);
      expect(find.text('fake-password-sentinel'), findsNothing);
      final serverCard = tester.getRect(find.byKey(const Key('serverCard-1')));
      expect(serverCard.left, closeTo(tester.getTopLeft(heading).dx, 0.1));
      expect(serverCard.right, closeTo(1440 - 24, 0.1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('mobile scrolls to SSH key and writes only selected secret', (
    tester,
  ) async {
    final repository = _FakeServerRepository();
    await setSize(tester, const Size(390, 420), repository: repository);
    await tester.tap(find.byIcon(Icons.dns_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('addServerButton')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('serverNameField')),
      'VPN node',
    );
    await tester.enterText(
      find.byKey(const Key('serverIpField')),
      '2001:db8::1',
    );
    await tester.enterText(find.byKey(const Key('serverPortField')), '22');
    await tester.enterText(
      find.byKey(const Key('serverUserField')),
      'operator',
    );
    await tester.enterText(
      find.byKey(const Key('serverPasswordField')),
      'unused-fake-password',
    );
    await tester.ensureVisible(find.byKey(const Key('serverPasswordField')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Показать пароль'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('serverPasswordField')))
          .obscureText,
      isFalse,
    );
    await tester.ensureVisible(find.byKey(const Key('serverAuthMethodField')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SSH-ключ'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('serverPasswordField')), findsNothing);
    await tester.tap(find.text('Пароль'));
    await tester.pumpAndSettle();
    final passwordField = tester.widget<TextField>(
      find.byKey(const Key('serverPasswordField')),
    );
    expect(passwordField.obscureText, isTrue);
    expect(passwordField.controller?.text, isEmpty);
    await tester.tap(find.text('SSH-ключ'));
    await tester.pumpAndSettle();
    final sshField = find.byKey(const Key('serverSshKeyField'));
    await tester.ensureVisible(sshField);
    await tester.pumpAndSettle();
    await tester.enterText(sshField, 'fake-private-key\nsecond-line');
    await tester.ensureVisible(find.byKey(const Key('saveServerButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('saveServerButton')));
    await tester.pumpAndSettle();
    expect(repository.lastDraft?.authMethod, ServerAuthMethod.ssh);
    expect(repository.lastDraft?.password, isNull);
    expect(
      repository.lastDraft?.sshPrivateKey,
      'fake-private-key\nsecond-line',
    );
    expect(find.text('[2001:db8::1]:22'), findsOneWidget);
    expect(find.text('operator · SSH-ключ'), findsOneWidget);
    expect(find.textContaining('fake-private-key'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('saved server appears at top after a long form is scrolled', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 9, 30);
    final repository = _FakeServerRepository()
      ..servers.addAll([
        for (var index = 1; index <= 20; index++)
          Server(
            id: index,
            name: 'Existing $index',
            ip: '192.0.2.$index',
            port: 22,
            user: 'operator',
            authMethod: ServerAuthMethod.password,
            createdAt: now,
            updatedAt: now,
          ),
      ]);
    await setSize(tester, const Size(1440, 520), repository: repository);
    await tester.tap(card('servers'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('addServerButton')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('serverNameField')),
      'New node',
    );
    await tester.enterText(
      find.byKey(const Key('serverIpField')),
      '192.0.2.30',
    );
    await tester.enterText(find.byKey(const Key('serverPortField')), '22');
    await tester.enterText(
      find.byKey(const Key('serverUserField')),
      'operator',
    );
    await tester.enterText(
      find.byKey(const Key('serverPasswordField')),
      'fake-secret',
    );
    await tester.ensureVisible(find.byKey(const Key('saveServerButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('saveServerButton')));
    await tester.pumpAndSettle();
    final cardRect = tester.getRect(find.byKey(const Key('serverCard-21')));
    final headerBottom = tester
        .getBottomLeft(find.byKey(const Key('appHeader')))
        .dy;
    expect(cardRect.top, greaterThan(headerBottom));
    expect(cardRect.bottom, lessThanOrEqualTo(520));
    expect(find.text('New node'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('save failure keeps form values and permits retry', (
    tester,
  ) async {
    final repository = _FakeServerRepository()..failSave = true;
    await setSize(tester, const Size(1440, 900), repository: repository);
    await tester.tap(card('servers'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('addServerButton')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('serverNameField')),
      'Retry node',
    );
    await tester.enterText(
      find.byKey(const Key('serverIpField')),
      '192.0.2.20',
    );
    await tester.enterText(find.byKey(const Key('serverPortField')), '443');
    await tester.enterText(
      find.byKey(const Key('serverUserField')),
      'operator',
    );
    await tester.enterText(
      find.byKey(const Key('serverPasswordField')),
      'fake-secret',
    );
    await tester.ensureVisible(find.byKey(const Key('saveServerButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('saveServerButton')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('serverSaveError')), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('serverPasswordField')))
          .controller
          ?.text,
      'fake-secret',
    );
    expect(repository.servers, isEmpty);
    repository.failSave = false;
    await tester.ensureVisible(find.byKey(const Key('saveServerButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('saveServerButton')));
    await tester.pumpAndSettle();
    expect(repository.servers, hasLength(1));
    expect(find.text('Retry node'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('loading error retries and saved servers survive reentry', (
    tester,
  ) async {
    final repository = _FakeServerRepository()
      ..failLoad = true
      ..loadGate = Completer<void>();
    await setSize(tester, const Size(1440, 900), repository: repository);
    await tester.tap(card('servers'));
    await tester.pump();
    expect(find.byKey(const Key('serverLoading')), findsOneWidget);
    repository.loadGate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Не удалось загрузить серверы'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('addServerButton')))
          .onPressed,
      isNull,
    );
    repository
      ..failLoad = false
      ..loadGate = null;
    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();
    expect(find.text('Серверов пока нет'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('addServerButton')))
          .onPressed,
      isNotNull,
    );
    await repository.addServer(
      const ServerDraft(
        name: 'Existing node',
        ip: '192.0.2.30',
        port: '443',
        user: 'operator',
        authMethod: ServerAuthMethod.password,
        password: 'fake-secret',
      ),
    );
    await tester.tap(find.text('Главная').first);
    await tester.pumpAndSettle();
    await tester.tap(card('servers'));
    await tester.pumpAndSettle();
    expect(find.text('Existing node'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await setSize(tester, const Size(1440, 900), repository: repository);
    await tester.tap(card('servers'));
    await tester.pumpAndSettle();
    expect(find.text('Existing node'), findsOneWidget);
    expect(find.text('fake-secret'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('repository opening failure can be retried', (tester) async {
    final repository = _FakeServerRepository();
    var failOpen = true;
    await setSize(
      tester,
      const Size(1440, 900),
      repositoryFactory: () async {
        if (failOpen) throw const ServerStorageException();
        return repository;
      },
    );
    await tester.tap(card('servers'));
    await tester.pumpAndSettle();
    expect(find.text('Не удалось загрузить серверы'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('addServerButton')))
          .onPressed,
      isNull,
    );
    failOpen = false;
    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();
    expect(find.text('Серверов пока нет'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('addServerButton')))
          .onPressed,
      isNotNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('server form remains usable at 320px', (tester) async {
    await setSize(tester, const Size(320, 568));
    await tester.tap(find.byIcon(Icons.dns_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('addServerButton')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byKey(const Key('addServerHeading')), findsOneWidget);
    expect(find.byKey(const Key('serverNameField')), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const Key('serverPortField'))).dy,
      greaterThan(tester.getTopLeft(find.byKey(const Key('serverIpField'))).dy),
    );
    await tester.ensureVisible(find.byKey(const Key('saveServerButton')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('saveServerButton')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('system back closes server form without creating a record', (
    tester,
  ) async {
    final repository = _FakeServerRepository();
    await setSize(tester, const Size(390, 844), repository: repository);
    await tester.tap(find.byIcon(Icons.dns_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('addServerButton')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('addServerScreen')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('addServerScreen')), findsNothing);
    expect(find.text('Серверов пока нет'), findsOneWidget);
    expect(repository.servers, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('repository stays open until an in-flight save completes', (
    tester,
  ) async {
    final repository = _FakeServerRepository()..saveGate = Completer<void>();
    await setSize(tester, const Size(1440, 900), repository: repository);
    await tester.tap(card('servers'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('addServerButton')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('serverNameField')), 'Node');
    await tester.enterText(find.byKey(const Key('serverIpField')), '192.0.2.5');
    await tester.enterText(find.byKey(const Key('serverPortField')), '22');
    await tester.enterText(
      find.byKey(const Key('serverUserField')),
      'operator',
    );
    await tester.enterText(
      find.byKey(const Key('serverPasswordField')),
      'fake-secret',
    );
    await tester.ensureVisible(find.byKey(const Key('saveServerButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('saveServerButton')));
    await tester.pump();
    await tester.tap(find.text('Главная').first);
    await tester.pumpAndSettle();
    expect(repository.closeCalls, 0);
    repository.saveGate!.complete();
    await tester.pumpAndSettle();
    expect(repository.closeCalls, 1);
    expect(repository.servers, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'ProviderScope override keeps storage lazy through theme changes',
    (tester) async {
      final repository = _FakeServerRepository();
      var opens = 0;
      tester.binding.platformDispatcher.localesTestValue = [const Locale('ru')];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            connectionProfileRepositoryProvider.overrideWith(
              (ref) async => FakeClientProfileRepository()..profiles.clear(),
            ),
            clientConnectionConfigBuilderProvider.overrideWithValue(
              FakeClientConfigBuilder(),
            ),
            clientConnectionRuntimeProvider.overrideWithValue(
              FakeClientRuntime(),
            ),
            serverRepositoryFactoryProvider.overrideWithValue(() async {
              opens++;
              return repository;
            }),
          ],
          child: const FreelyApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ProviderScope), findsOneWidget);
      expect(opens, 0);
      await tester.tap(find.byTooltip('Включить тёмную тему'));
      await tester.pumpAndSettle();
      expect(opens, 0);
      await tester.tap(card('servers'));
      await tester.pumpAndSettle();
      expect(opens, 1);
      await tester.tap(find.byTooltip('Включить светлую тему'));
      await tester.pumpAndSettle();
      expect(opens, 1);
      expect(repository.closeCalls, 0);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(repository.closeCalls, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'unexpected save errors preserve fields and show only safe text',
    (tester) async {
      final repository = _FakeServerRepository()
        ..saveError = StateError('fake-secret-sentinel');
      await setSize(tester, const Size(1440, 900), repository: repository);
      await tester.tap(card('servers'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('addServerButton')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('serverNameField')),
        'Safe node',
      );
      await tester.enterText(
        find.byKey(const Key('serverIpField')),
        '192.0.2.8',
      );
      await tester.enterText(find.byKey(const Key('serverPortField')), '443');
      await tester.enterText(
        find.byKey(const Key('serverUserField')),
        'operator',
      );
      await tester.enterText(
        find.byKey(const Key('serverPasswordField')),
        'fake-secret-sentinel',
      );
      await tester.ensureVisible(find.byKey(const Key('saveServerButton')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('saveServerButton')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('serverSaveError')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const Key('serverSaveError'))).data,
        'Не удалось сохранить сервер. Повторите попытку.',
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              widget.data?.contains('fake-secret-sentinel') == true,
        ),
        findsNothing,
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('serverPasswordField')))
            .obscureText,
        isTrue,
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('serverPasswordField')))
            .controller
            ?.text,
        'fake-secret-sentinel',
      );
      expect(repository.servers, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
