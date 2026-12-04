import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/app/freely_app.dart';
import 'package:freely/app/shell/app_section.dart';
import 'package:freely/app/shell/app_section_controller.dart';
import 'package:freely/core/theme/theme_controller.dart';
import 'package:freely/features/servers/application/server_providers.dart';
import 'package:freely/features/servers/application/servers_controller.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/domain/server_repository.dart';
import 'package:freely/features/settings/application/locale_controller.dart';
import 'package:freely/features/xray_connections/application/managed_connections_controller.dart';

import 'support/empty_managed_connection_repository.dart';

const _secret = 'fake-edit-secret-sentinel';

Server _server(
  int id, {
  ServerAuthMethod auth = ServerAuthMethod.password,
  bool long = false,
}) => Server(
  id: id,
  name: long
      ? 'A very long saved server name with multiple words '
            'and Русский текст $id'
      : 'Saved node $id',
  ip: long ? '2001:db8:1234:5678:abcd:ef01:2345:6789' : '192.0.2.$id',
  port: 22,
  user: 'operator',
  authMethod: auth,
  createdAt: DateTime.utc(2026, 10),
  updatedAt: DateTime.utc(2026, 10),
);

class _Repository implements ServerRepository {
  new({ServerAuthMethod auth = ServerAuthMethod.password, bool long = false})
    : servers = [_server(1, auth: auth, long: long), _server(2)];
  final List<Server> servers;
  int reads = 0;
  int updates = 0;
  int deletes = 0;
  int closes = 0;
  Exception? readError;
  Exception? updateError;
  Exception? deleteError;
  Completer<void>? readGate;
  Completer<void>? updateGate;
  Completer<void>? deleteGate;
  ServerDraft? savedDraft;

  @override
  Future<List<Server>> listServers() async => List.of(servers);

  @override
  Future<Server> addServer(ServerDraft draft) async =>
      throw UnimplementedError();

  @override
  Future<ServerDraft> readServerDraft(
    int id, {
    DateTime? expectedUpdatedAt,
  }) async {
    reads++;
    await readGate?.future;
    if (readError != null) throw readError!;
    final server = servers.firstWhere((server) => server.id == id);
    return ServerDraft(
      name: server.name,
      ip: server.ip,
      port: '${server.port}',
      user: server.user,
      authMethod: server.authMethod,
      password: server.authMethod == ServerAuthMethod.password ? _secret : null,
      sshPrivateKey: server.authMethod == ServerAuthMethod.ssh
          ? '  $_secret\nsynthetic-key\n'
          : null,
    );
  }

  @override
  Future<Server> updateServer(int id, ServerDraft draft) async {
    updates++;
    savedDraft = draft;
    await updateGate?.future;
    if (updateError != null) throw updateError!;
    final index = servers.indexWhere((server) => server.id == id);
    final previous = servers[index];
    final updated = Server(
      id: id,
      name: draft.name.trim(),
      ip: draft.ip.trim(),
      port: int.parse(draft.port),
      user: draft.user.trim(),
      authMethod: draft.authMethod,
      createdAt: previous.createdAt,
      updatedAt: DateTime.utc(2026, 10, 2),
    );
    servers[index] = updated;
    return updated;
  }

  @override
  Future<void> deleteServer(int id) async {
    deletes++;
    await deleteGate?.future;
    if (deleteError != null) throw deleteError!;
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
  WidgetTester tester,
  _Repository repository, {
  Size size = const Size(1440, 900),
  LocalePreference locale = LocalePreference.english,
  ThemeMode theme = ThemeMode.light,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        managedConnectionRepositoryProvider.overrideWith(
          (ref) async => const EmptyManagedConnectionRepository(),
        ),
        serverRepositoryFactoryProvider.overrideWithValue(
          () async => repository,
        ),
      ],
      child: const FreelyApp(),
    ),
  );
  final container = ProviderScope.containerOf(
    tester.element(find.byType(FreelyApp)),
  );
  container.read(localePreferenceProvider.notifier).preference = locale;
  container.read(themeModeProvider.notifier).mode = theme;
  container.read(appSectionProvider.notifier).section = AppSection.servers;
  await tester.pumpAndSettle();
  return container;
}

Future<void> _tap(WidgetTester tester, String key, {bool settle = true}) async {
  final finder = find.byKey(Key(key));
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }
}

Future<void> _openDetail(WidgetTester tester, {int id = 1}) =>
    _tap(tester, 'serverCard-$id');
Future<void> _edit(WidgetTester tester, {bool settle = true}) =>
    _tap(tester, 'editServerButton', settle: settle);
String? _value(WidgetTester tester, String key) =>
    tester.widget<TextField>(find.byKey(Key(key))).controller?.text;
void _noSecretText() => expect(
  find.byWidgetPredicate(
    (widget) => widget is Text && widget.data?.contains(_secret) == true,
  ),
  findsNothing,
);

void main() {
  testWidgets(
    'record tap shows selected metadata and back restores list without IO',
    (tester) async {
      final repository = _Repository();
      final container = await _mount(tester, repository);
      await _openDetail(tester, id: 2);
      expect(
        tester.widget<Text>(find.byKey(const Key('serverDetailName'))).data,
        'Saved node 2',
      );
      expect(find.text('192.0.2.2'), findsOneWidget);
      expect(find.text('22'), findsOneWidget);
      expect(find.text('operator'), findsOneWidget);
      expect(container.read(appSectionProvider), AppSection.servers);
      expect(repository.reads + repository.updates + repository.deletes, 0);
      expect(
        tester
            .widget<OutlinedButton>(
              find.descendant(
                of: find.byKey(const Key('restartServerButton')),
                matching: find.byType(OutlinedButton),
              ),
            )
            .onPressed,
        isNull,
      );
      for (final copy in tester.widgetList<IconButton>(
        find.byWidgetPredicate(
          (widget) =>
              widget is IconButton && widget.tooltip == 'Copy IP address',
        ),
      )) {
        expect(copy.onPressed, isNull);
      }
      for (final text in [
        '32%',
        'Online',
        'Ubuntu',
        '12.4',
        '13:00',
        'Frankfurt',
      ]) {
        expect(find.textContaining(text), findsNothing);
      }
      _noSecretText();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('serverCard-2')), findsOneWidget);
      await _openDetail(tester);
      await _tap(tester, 'allServersButton');
      expect(find.byKey(const Key('serverCard-1')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'menu edits correct record, prefill password is local and cancel discards',
    (tester) async {
      final repository = _Repository();
      final container = await _mount(tester, repository);
      await _openDetail(tester, id: 2);
      await _tap(tester, 'serverActionsMenu');
      await tester.tap(find.text('Edit server').last);
      await tester.pumpAndSettle();
      expect(_value(tester, 'serverNameField'), 'Saved node 2');
      expect(_value(tester, 'serverPasswordField'), _secret);
      final password = tester.widget<TextField>(
        find.byKey(const Key('serverPasswordField')),
      );
      expect(password.obscureText, isTrue);
      expect(password.enableSuggestions, isFalse);
      expect(password.autocorrect, isFalse);
      expect(find.byKey(const Key('serverSshKeyField')), findsNothing);
      expect(
        container.read(serversControllerProvider).toString(),
        isNot(contains(_secret)),
      );
      await tester.enterText(
        find.byKey(const Key('serverNameField')),
        'Discarded name',
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('editServerScreen')), findsNothing);
      expect(find.text('Saved node 2'), findsOneWidget);
      expect(repository.updates, 0);
      _noSecretText();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'SSH prefill retains exact bytes and auth switches clear both secrets',
    (tester) async {
      final repository = _Repository(auth: ServerAuthMethod.ssh);
      await _mount(tester, repository);
      await _openDetail(tester);
      await _edit(tester);
      expect(
        _value(tester, 'serverSshKeyField'),
        '  $_secret\nsynthetic-key\n',
      );
      expect(find.byKey(const Key('serverPasswordField')), findsNothing);
      await tester.tap(find.text('Password'));
      await tester.pumpAndSettle();
      expect(_value(tester, 'serverPasswordField'), isEmpty);
      await tester.enterText(
        find.byKey(const Key('serverPasswordField')),
        'fake replacement',
      );
      await tester.tap(find.text('SSH key'));
      await tester.pumpAndSettle();
      expect(_value(tester, 'serverSshKeyField'), isEmpty);
      await tester.tap(find.text('Password'));
      await tester.pumpAndSettle();
      expect(_value(tester, 'serverPasswordField'), isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(repository.servers.first.authMethod, ServerAuthMethod.ssh);
      expect(repository.updates, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'validation retains fields and successful update refreshes detail and list',
    (tester) async {
      final repository = _Repository();
      await _mount(tester, repository);
      await _openDetail(tester);
      await _edit(tester);
      await tester.enterText(find.byKey(const Key('serverPortField')), '0');
      await _tap(tester, 'saveServerButton');
      expect(find.text('Enter a port from 1 to 65535'), findsOneWidget);
      expect(repository.updates, 0);
      expect(_value(tester, 'serverPasswordField'), _secret);
      await tester.enterText(find.byKey(const Key('serverPortField')), '443');
      await tester.enterText(
        find.byKey(const Key('serverNameField')),
        'Renamed saved node',
      );
      await _tap(tester, 'saveServerButton');
      expect(find.byKey(const Key('serverDetailScreen')), findsOneWidget);
      expect(find.text('Renamed saved node'), findsOneWidget);
      expect(find.text('443'), findsOneWidget);
      expect(repository.updates, 1);
      expect(repository.servers.length, 2);
      expect(repository.servers.first.id, 1);
      _noSecretText();
      await _tap(tester, 'allServersButton');
      expect(find.text('Renamed saved node'), findsOneWidget);
      expect(find.text('Saved node 2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final notFound in [false, true]) {
    testWidgets('edit load safe failure and retry: notFound=$notFound', (
      tester,
    ) async {
      final repository = _Repository()
        ..readError = notFound
            ? const ServerNotFoundException()
            : Exception(_secret);
      await _mount(tester, repository);
      await _openDetail(tester);
      await _edit(tester);
      expect(find.byType(TextField), findsNothing);
      expect(find.byKey(const Key('retryServerEdit')), findsOneWidget);
      expect(
        find.textContaining(
          notFound ? 'Server not found' : 'Could not load server details',
        ),
        findsOneWidget,
      );
      _noSecretText();
      repository.readError = null;
      await _tap(tester, 'retryServerEdit');
      expect(_value(tester, 'serverPasswordField'), _secret);
      expect(repository.reads, 2);
      expect(tester.takeException(), isNull);
    });
    testWidgets('edit save safe failure retains input: notFound=$notFound', (
      tester,
    ) async {
      final repository = _Repository()
        ..updateError = notFound
            ? const ServerNotFoundException()
            : Exception(_secret);
      await _mount(tester, repository);
      await _openDetail(tester);
      await _edit(tester);
      await tester.enterText(
        find.byKey(const Key('serverNameField')),
        'Retained edit',
      );
      await _tap(tester, 'saveServerButton');
      expect(find.byKey(const Key('editServerScreen')), findsOneWidget);
      expect(
        find.textContaining(
          notFound ? 'Server not found' : 'Could not save the server',
        ),
        findsOneWidget,
      );
      expect(_value(tester, 'serverNameField'), 'Retained edit');
      expect(_value(tester, 'serverPasswordField'), _secret);
      expect(repository.servers.first.name, 'Saved node 1');
      _noSecretText();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'locale and theme rebuilds preserve dirty edit and single pending save',
    (tester) async {
      final repository = _Repository()..updateGate = Completer<void>();
      final container = await _mount(tester, repository);
      await _openDetail(tester);
      await _edit(tester);
      await tester.enterText(
        find.byKey(const Key('serverNameField')),
        'Local change',
      );
      container.read(localePreferenceProvider.notifier).preference =
          LocalePreference.russian;
      container.read(themeModeProvider.notifier).mode = ThemeMode.dark;
      await tester.pumpAndSettle();
      expect(_value(tester, 'serverNameField'), 'Local change');
      expect(_value(tester, 'serverPasswordField'), _secret);
      expect(repository.reads, 1);
      await _tap(tester, 'saveServerButton');
      await _tap(tester, 'saveServerButton');
      container.read(localePreferenceProvider.notifier).preference =
          LocalePreference.english;
      await tester.pumpAndSettle();
      expect(repository.updates, 1);
      expect(_value(tester, 'serverPasswordField'), _secret);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('editServerScreen')), findsOneWidget);
      repository.updateGate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Local change'), findsOneWidget);
      expect(find.byKey(const Key('serverDetailScreen')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final globalExit in [false, true]) {
    testWidgets(
      'late edit read does not reopen disposed form: global=$globalExit',
      (tester) async {
        final repository = _Repository()..readGate = Completer<void>();
        final container = await _mount(tester, repository);
        await _openDetail(tester);
        await _edit(tester, settle: false);
        expect(find.byType(TextField), findsNothing);
        if (globalExit) {
          container.read(appSectionProvider.notifier).section =
              AppSection.connections;
          await tester.pump();
        } else {
          await _tap(tester, 'cancelServerEditLoad', settle: false);
        }
        repository.readGate!.complete();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('editServerScreen')), findsNothing);
        expect(repository.reads, 1);
        expect(repository.closes, globalExit ? 1 : 0);
        _noSecretText();
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final exit in ['cancel', 'barrier', 'back']) {
    testWidgets('delete confirmation $exit does no IO', (tester) async {
      final repository = _Repository();
      await _mount(tester, repository);
      await _openDetail(tester);
      await _tap(tester, 'deleteServerButton');
      expect(
        find.text(
          'Server “Saved node 1” will be deleted from this device. '
          'Local VPN connection records will be deleted; '
          'remote configuration will remain.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('192.0.2.1'), findsOneWidget);
      if (exit == 'cancel') {
        await _tap(tester, 'cancelDeleteServer');
      } else if (exit == 'barrier') {
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
      } else {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      expect(find.byKey(const Key('deleteServerDialog')), findsNothing);
      expect(find.byKey(const Key('serverDetailScreen')), findsOneWidget);
      expect(repository.deletes, 0);
      expect(repository.servers.length, 2);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'menu delete confirms selected target then last deletion shows empty list',
    (tester) async {
      final repository = _Repository();
      await _mount(tester, repository);
      await _openDetail(tester, id: 2);
      await _tap(tester, 'serverActionsMenu');
      await tester.tap(find.text('Delete server').last);
      await tester.pumpAndSettle();
      await _tap(tester, 'confirmDeleteServer');
      expect(find.byKey(const Key('serverCard-1')), findsOneWidget);
      expect(find.byKey(const Key('serverCard-2')), findsNothing);
      await _openDetail(tester);
      await _tap(tester, 'deleteServerButton');
      await _tap(tester, 'confirmDeleteServer');
      expect(find.text('No servers yet'), findsOneWidget);
      expect(find.byKey(const Key('addServerButton')), findsOneWidget);
      expect(repository.deletes, 2);
      expect(tester.takeException(), isNull);
    },
  );

  for (final notFound in [false, true]) {
    testWidgets(
      'delete safe failure keeps detail and supports retry: notFound=$notFound',
      (tester) async {
        final repository = _Repository()
          ..deleteError = notFound
              ? const ServerNotFoundException()
              : Exception(_secret);
        await _mount(tester, repository);
        await _openDetail(tester);
        await _tap(tester, 'deleteServerButton');
        await _tap(tester, 'confirmDeleteServer');
        expect(find.byKey(const Key('serverDetailScreen')), findsOneWidget);
        expect(find.byKey(const Key('serverDeleteError')), findsOneWidget);
        expect(repository.servers.length, 2);
        _noSecretText();
        repository.deleteError = null;
        await _tap(tester, 'deleteServerButton');
        await _tap(tester, 'confirmDeleteServer');
        expect(repository.deletes, 2);
        expect(find.byKey(const Key('serverCard-2')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final leaves in [false, true]) {
    testWidgets(
      'pending delete serializes actions and ignores stale navigation: '
      'leaves=$leaves',
      (tester) async {
        final repository = _Repository()..deleteGate = Completer<void>();
        final container = await _mount(tester, repository);
        await _openDetail(tester);
        await _tap(tester, 'deleteServerButton');
        await _tap(tester, 'confirmDeleteServer', settle: false);
        expect(repository.deletes, 1);
        expect(
          tester
              .widget<OutlinedButton>(
                find.descendant(
                  of: find.byKey(const Key('deleteServerButton')),
                  matching: find.byType(OutlinedButton),
                ),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<OutlinedButton>(
                find.descendant(
                  of: find.byKey(const Key('editServerButton')),
                  matching: find.byType(OutlinedButton),
                ),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextButton>(find.byKey(const Key('allServersButton')))
              .onPressed,
          isNull,
        );
        container.read(localePreferenceProvider.notifier).preference =
            LocalePreference.russian;
        container.read(themeModeProvider.notifier).mode = ThemeMode.dark;
        await tester.pump();
        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(find.byKey(const Key('serverDetailScreen')), findsOneWidget);
        if (leaves) {
          container.read(appSectionProvider.notifier).section =
              AppSection.connections;
          await tester.pump();
        }
        repository.deleteGate!.complete();
        await tester.pumpAndSettle();
        expect(repository.deletes, 1);
        expect(repository.closes, leaves ? 1 : 0);
        expect(
          container.read(appSectionProvider),
          leaves ? AppSection.connections : AppSection.servers,
        );
        expect(find.byKey(const Key('serverDetailScreen')), findsNothing);
        _noSecretText();
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final fails in [false, true]) {
    testWidgets('leaving pending edit save ignores late result: fails=$fails', (
      tester,
    ) async {
      final repository = _Repository()
        ..updateGate = Completer<void>()
        ..updateError = fails ? Exception(_secret) : null;
      final container = await _mount(tester, repository);
      await _openDetail(tester);
      await _edit(tester);
      await _tap(tester, 'saveServerButton');
      container.read(appSectionProvider.notifier).section =
          AppSection.connections;
      await tester.pumpAndSettle();
      expect(repository.closes, 0);
      repository.updateGate!.complete();
      await tester.pumpAndSettle();
      expect(repository.closes, 1);
      expect(find.byKey(const Key('editServerScreen')), findsNothing);
      expect(find.byKey(const Key('serverDetailScreen')), findsNothing);
      expect(container.read(appSectionProvider), AppSection.connections);
      _noSecretText();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('locale and theme changes during edit read load only once', (
    tester,
  ) async {
    final repository = _Repository()..readGate = Completer<void>();
    final container = await _mount(tester, repository);
    await _openDetail(tester);
    await _edit(tester, settle: false);
    container.read(localePreferenceProvider.notifier).preference =
        LocalePreference.russian;
    container.read(themeModeProvider.notifier).mode = ThemeMode.dark;
    await tester.pump();
    expect(repository.reads, 1);
    expect(find.text('Загрузка параметров сервера'), findsOneWidget);
    repository.readGate!.complete();
    await tester.pumpAndSettle();
    expect(_value(tester, 'serverPasswordField'), _secret);
    expect(repository.reads, 1);
    expect(tester.takeException(), isNull);
  });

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
  for (final locale in [LocalePreference.russian, LocalePreference.english]) {
    for (final theme in [ThemeMode.light, ThemeMode.dark]) {
      for (final size in dimensions) {
        testWidgets('detail and edit layout ${locale.name} ${theme.name} '
            '${size.width}x${size.height}', (tester) async {
          final repository = _Repository(long: true);
          await _mount(
            tester,
            repository,
            size: size,
            locale: locale,
            theme: theme,
          );
          await _openDetail(tester);
          final detail = tester.getRect(
            find.byKey(const Key('serverDetailScreen')),
          );
          expect(detail.left, greaterThanOrEqualTo(0));
          expect(detail.right, lessThanOrEqualTo(size.width));
          expect(find.text(repository.servers.first.ip), findsOneWidget);
          await _edit(tester);
          expect(
            _value(tester, 'serverNameField'),
            repository.servers.first.name,
          );
          await _tap(tester, 'saveServerButton');
          expect(find.byKey(const Key('serverDetailScreen')), findsOneWidget);
          await _tap(tester, 'deleteServerButton');
          await _tap(tester, 'cancelDeleteServer');
          expect(find.byKey(const Key('serverDetailScreen')), findsOneWidget);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
