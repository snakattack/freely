import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/core/localization/generated/app_localizations.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/features/servers/application/server_connection_controller.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/presentation/server_connection_boundary.dart';
import 'package:freely/features/xray/application/xray_controller.dart';
import 'package:freely/features/xray_connections/application/managed_connections_controller.dart';
import 'package:freely/features/xray_connections/domain/managed_connection.dart';
import 'package:freely/features/xray_connections/presentation/managed_connections_section.dart';
import 'package:freely/features/xray_connections/protocols/vless_reality/vless_reality_handler.dart';

final _moment = DateTime.utc(2026);
final _server = Server(
  id: 1,
  name: 'Synthetic server',
  ip: '192.0.2.2',
  port: 22,
  user: 'root',
  authMethod: ServerAuthMethod.ssh,
  createdAt: _moment,
  updatedAt: _moment,
);
final ({int serverId, DateTime updatedAt}) _target = (
  serverId: 1,
  updatedAt: _moment,
);

final _record = ManagedXrayConnection(
  id: 'saved',
  serverId: 1,
  name: 'Saved VPN',
  typeId: 'vless-reality',
  port: 8443,
  createdAt: _moment,
  updatedAt: _moment,
);

class _Connection extends ServerConnectionController {
  new() : super(_target);
  @override
  ServerConnectionState build() =>
      const ServerConnectionState(phase: ServerConnectionPhase.connected);
  @override
  Future<void> connect() async {}
  @override
  Future<void> disconnect() async => state = const ServerConnectionState();
}

class _Xray extends XrayController {
  new() : super(_target);
  @override
  XrayState build() =>
      const XrayState(presence: XrayPresence.installed, version: 'v26.3.27');
}

class _Managed extends ManagedConnectionsController {
  new() : super(_target);
  int creates = 0;
  int updates = 0;
  int deletes = 0;
  String? changedId;
  bool saved = false;
  ManagedConnectionError? actionError;
  Completer<void>? gate;
  ConnectionDraft? draft;
  @override
  ManagedConnectionsState build() => ManagedConnectionsState(
    records: saved ? [_record] : [],
    refreshError: ManagedConnectionError.unconfirmed,
  );
  @override
  Future<({String name, String typeId, ConnectionDraft draft})?> editDraft(
    String id,
  ) async => (
    name: _record.name,
    typeId: _record.typeId,
    draft: const VlessRealityDraft(
      port: 8443,
      target: '1.1.1.1',
      serverName: 'example.com',
    ),
  );
  @override
  Future<bool> update(
    String id,
    String name,
    ConnectionDraft draft, {
    String? sudoPassword,
  }) async {
    updates++;
    changedId = id;
    this.draft = draft;
    state = ManagedConnectionsState(records: [_record], error: actionError);
    return actionError == null;
  }

  @override
  Future<bool> delete(String id, {String? sudoPassword}) async {
    deletes++;
    changedId = id;
    state = const ManagedConnectionsState();
    return true;
  }

  @override
  Future<bool> create(
    String name,
    String typeId,
    ConnectionDraft draft, {
    String? sudoPassword,
  }) async {
    creates++;
    this.draft = draft;
    state = const ManagedConnectionsState(
      busy: true,
      stage: ConnectionCreationStage.applying,
    );
    await gate?.future;
    state = ManagedConnectionsState(
      records: [
        ManagedXrayConnection(
          id: 'synthetic',
          serverId: 1,
          name: name,
          typeId: typeId,
          port: (draft as VlessRealityDraft).port ?? 443,
          createdAt: _moment,
          updatedAt: _moment,
          status: ManagedConnectionStatus.configured,
        ),
      ],
    );
    return true;
  }
}

Widget _app(
  _Managed managed, {
  String locale = 'ru',
  bool dark = true,
  double width = 360,
  bool boundary = false,
  VoidCallback? onBack,
  _Connection? connection,
  GlobalKey<ManagedConnectionsSectionState>? sectionKey,
}) => ProviderScope(
  overrides: [
    serverConnectionControllerProvider(_target)
        .overrideWith(() => connection ?? _Connection()),
    xrayControllerProvider(_target).overrideWith(_Xray.new),
    managedConnectionsControllerProvider(_target).overrideWith(() => managed),
  ],
  child: MaterialApp(
    locale: Locale(locale),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    theme: dark ? AppTheme.dark : AppTheme.light,
    home: Scaffold(
      body: SingleChildScrollView(
        child: SizedBox(
          width: width,
          child: boundary
              ? ServerConnectionBoundary(
                  server: _server,
                  busy: false,
                  deleting: false,
                  error: null,
                  onBack: onBack ?? () {},
                  onEdit: () {},
                  onDelete: (_) {},
                )
              : ManagedConnectionsSection(server: _server, key: sectionKey),
        ),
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

Future<void> _openCreate(WidgetTester tester, {bool quick = false}) async {
  await _tap(
    tester,
    quick ? 'quickCreateVpnConnectionButton' : 'openConnectionCreateButton',
  );
  await _tap(tester, 'connectionType-vless-reality');
}

String _value(WidgetTester tester, String key) =>
    tester.widget<TextField>(find.byKey(Key(key))).controller!.text;

VoidCallback? _action(WidgetTester tester, String key) => tester
    .widget<OutlinedButton>(
      find.descendant(
        of: find.byKey(Key(key)),
        matching: find.byType(OutlinedButton),
      ),
    )
    .onPressed;

void main() {
  for (final locale in ['ru', 'en']) {
    testWidgets('unsupported Xray layout has a specific message in $locale', (
      tester,
    ) async {
      final managed = _Managed()
        ..saved = true
        ..actionError = ManagedConnectionError.unsupportedLayout;
      await tester.pumpWidget(_app(managed, locale: locale));
      await tester.pumpAndSettle();
      await _tap(tester, 'editConnection-saved');
      await _tap(tester, 'saveManagedConnectionButton');
      await _tap(tester, 'confirmConnectionUpdate');
      expect(
        tester.widget<Text>(find.byKey(const Key('connectionInputError'))).data,
        locale == 'ru'
            ? 'Структура установки Xray на сервере не поддерживается. Freely поддерживает стандартную установку Linux/systemd с одним файлом конфигурации.'
            : 'The Xray installation layout on the server is unsupported. Freely supports a standard Linux/systemd installation with a single configuration file.',
      );
      expect(_value(tester, 'connectionNameField'), 'Saved VPN');
      expect(tester.takeException(), isNull);
    });

    testWidgets('form preserves draft across theme and locale $locale', (
      tester,
    ) async {
      final managed = _Managed();
      await tester.pumpWidget(_app(managed, locale: locale));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const Key('openConnectionCreateButton')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('connectionType-vless-reality')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('connectionNameField')), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const Key('connectionTargetField')),
      );
      expect(
        find.byKey(const Key('connectionTargetField')).hitTestable(),
        findsOneWidget,
      );
      expect(find.byKey(const Key('connectionAdvanced')), findsNothing);
      expect(
        find.text('Ключи и безопасные параметры создаются автоматически.'),
        findsNothing,
      );
      await tester.enterText(
        find.byKey(const Key('connectionNameField')),
        'Office VPN',
      );
      await tester.enterText(
        find.byKey(const Key('connectionPortField')),
        '8443',
      );
      await tester.pumpWidget(
        _app(managed, locale: locale == 'ru' ? 'en' : 'ru', dark: false),
      );
      await tester.pumpAndSettle();
      expect(find.text('Office VPN'), findsOneWidget);
      expect(find.text('8443'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('connectionFormBack')));
      await tester.tap(find.byKey(const Key('connectionFormBack')));
      await tester.pumpAndSettle();
      expect(managed.creates, 0);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('cancel is harmless; create displays real progress and row', (
    tester,
  ) async {
    final managed = _Managed()..gate = Completer<void>();
    await tester.pumpWidget(_app(managed, width: 700));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('openConnectionCreateButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('connectionType-vless-reality')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('connectionNameField')),
      'Office VPN',
    );
    await tester.ensureVisible(
      find.byKey(const Key('createManagedConnectionButton')),
    );
    await tester.tap(find.byKey(const Key('createManagedConnectionButton')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('connectionCreateConfirmation')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('cancelConnectionCreate')));
    await tester.pumpAndSettle();
    expect(managed.creates, 0);
    await tester.ensureVisible(
      find.byKey(const Key('createManagedConnectionButton')),
    );
    await tester.tap(find.byKey(const Key('createManagedConnectionButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirmConnectionCreate')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(managed.creates, 1);
    expect(find.byKey(const Key('connectionCreationProgress')), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const Key('createManagedConnectionButton')),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<TextButton>(find.byKey(const Key('connectionFormBack')))
          .onPressed,
      isNotNull,
    );
    managed.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('connection-synthetic')), findsOneWidget);
    expect(find.text('Office VPN'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('edit prefills exact public values and only updates chosen row', (
    tester,
  ) async {
    final managed = _Managed()..saved = true;
    await tester.pumpWidget(_app(managed));
    await tester.pumpAndSettle();
    expect(find.text('Исход не подтверждён'), findsNothing);
    expect(find.byKey(const Key('managedConnectionError')), findsNothing);
    await _tap(tester, 'editConnection-saved');
    expect(find.byKey(const Key('connectionEditorDialog')), findsOneWidget);
    expect(_value(tester, 'connectionNameField'), 'Saved VPN');
    expect(_value(tester, 'connectionPortField'), '8443');
    expect(_value(tester, 'connectionTargetField'), '1.1.1.1');
    expect(_value(tester, 'connectionSniField'), 'example.com');
    await _tap(tester, 'connectionFormBack');
    expect(managed.updates, 0);
    await _tap(tester, 'editConnection-saved');
    await tester.enterText(
      find.byKey(const Key('connectionNameField')),
      'Updated VPN',
    );
    await tester.enterText(
      find.byKey(const Key('connectionPortField')),
      '9443',
    );
    await _tap(tester, 'saveManagedConnectionButton');
    await _tap(tester, 'cancelConnectionUpdate');
    expect(managed.updates, 0);
    expect(_value(tester, 'connectionNameField'), 'Updated VPN');
    await _tap(tester, 'saveManagedConnectionButton');
    final confirm = tester
        .widget<FilledButton>(find.byKey(const Key('confirmConnectionUpdate')))
        .onPressed!;
    confirm();
    confirm();
    await tester.pumpAndSettle();
    expect(managed.updates, 1);
    expect(managed.changedId, 'saved');
    expect((managed.draft! as VlessRealityDraft).port, 9443);
    expect((managed.draft! as VlessRealityDraft).target, '1.1.1.1');
    expect(find.byKey(const Key('connectionEditorDialog')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'delete confirmation cancel is harmless and confirms selected row once',
    (tester) async {
      final managed = _Managed()..saved = true;
      await tester.pumpWidget(_app(managed));
      await tester.pumpAndSettle();
      await _tap(tester, 'deleteConnection-saved');
      expect(
        find.byKey(const Key('connectionDeleteConfirmation')),
        findsOneWidget,
      );
      expect(find.text('Synthetic server · Saved VPN · 8443'), findsOneWidget);
      await _tap(tester, 'cancelConnectionDelete');
      expect(managed.deletes, 0);
      expect(find.byKey(const Key('connection-saved')), findsOneWidget);
      await _tap(tester, 'deleteConnection-saved');
      final confirm = tester
          .widget<FilledButton>(
            find.byKey(const Key('confirmConnectionDelete')),
          )
          .onPressed!;
      confirm();
      confirm();
      await tester.pumpAndSettle();
      expect(managed.deletes, 1);
      expect(managed.changedId, 'saved');
      expect(find.byKey(const Key('connection-saved')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'explicit unknown operation stays contextual and retains edit draft',
    (tester) async {
      final managed = _Managed()
        ..saved = true
        ..actionError = ManagedConnectionError.unconfirmed;
      await tester.pumpWidget(_app(managed));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('managedConnectionError')), findsNothing);
      await _tap(tester, 'editConnection-saved');
      await _tap(tester, 'saveManagedConnectionButton');
      await _tap(tester, 'confirmConnectionUpdate');
      expect(find.byKey(const Key('connectionInputError')), findsOneWidget);
      expect(_value(tester, 'connectionNameField'), 'Saved VPN');
      expect(managed.updates, 1);
      await _tap(tester, 'closeConnectionEditor');
      expect(find.byKey(const Key('managedConnectionError')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final leave in ['disconnect', 'back']) {
    testWidgets('shared quick modal blocks actions and closes on $leave', (
      tester,
    ) async {
      final managed = _Managed();
      var backs = 0;
      await tester.pumpWidget(
        _app(managed, boundary: true, width: 700, onBack: () => backs++),
      );
      await tester.pumpAndSettle();
      await _openCreate(tester, quick: true);
      expect(find.byKey(const Key('connectionEditorDialog')), findsOneWidget);
      expect(_action(tester, 'restartServerButton'), isNull);
      expect(_action(tester, 'quickCreateVpnConnectionButton'), isNull);
      expect(_action(tester, 'serverConnectionButton'), isNotNull);
      await tester.enterText(
        find.byKey(const Key('connectionNameField')),
        'VPN',
      );
      await _tap(tester, 'createManagedConnectionButton');
      final stale = tester
          .widget<FilledButton>(
            find.byKey(const Key('confirmConnectionCreate')),
          )
          .onPressed!;
      if (leave == 'disconnect') {
        _action(tester, 'serverConnectionButton')!();
      } else {
        tester
            .widget<TextButton>(find.byKey(const Key('allServersButton')))
            .onPressed!();
      }
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('connectionEditorDialog')), findsNothing);
      expect(
        find.byKey(const Key('connectionCreateConfirmation')),
        findsNothing,
      );
      expect(managed.creates, 0);
      expect(backs, leave == 'back' ? 1 : 0);
      expect(stale, isNotNull);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'pending operation can close while keeping progress and blockers',
    (tester) async {
      final managed = _Managed()..gate = Completer<void>();
      await tester.pumpWidget(_app(managed, boundary: true, width: 700));
      await tester.pumpAndSettle();
      await _openCreate(tester, quick: true);
      await tester.enterText(
        find.byKey(const Key('connectionNameField')),
        'VPN',
      );
      await _tap(tester, 'createManagedConnectionButton');
      await tester.tap(find.byKey(const Key('confirmConnectionCreate')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final close = tester.widget<IconButton>(
        find.byKey(const Key('closeConnectionEditor')),
      );
      expect(close.onPressed, isNotNull);
      close.onPressed!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('connectionEditorDialog')), findsNothing);
      expect(
        find.byKey(const Key('connectionCreationProgress')),
        findsOneWidget,
      );
      expect(_action(tester, 'quickCreateVpnConnectionButton'), isNull);
      expect(_action(tester, 'serverConnectionButton'), isNotNull);
      expect(managed.creates, 1);
      managed.gate!.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('connection-synthetic')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final size in [
    const Size(320, 568),
    const Size(1440, 900),
    const Size(800, 220),
  ]) {
    for (final locale in ['ru', 'en']) {
      for (final dark in [false, true]) {
        testWidgets('styled modal fields scroll ${size.width}x${size.height} '
            '$locale dark=$dark', (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await tester.pumpWidget(
            _app(_Managed(), locale: locale, dark: dark, width: size.width),
          );
          await tester.pumpAndSettle();
          await _openCreate(tester);
          final dialog = tester.widget<Dialog>(
            find.byKey(const Key('connectionEditorDialog')),
          );
          final palette = (dark ? AppTheme.dark : AppTheme.light)
              .extension<AppPalette>()!;
          expect(dialog.backgroundColor, palette.surface);
          final shape = dialog.shape! as RoundedRectangleBorder;
          expect(shape.side.color, palette.border);
          expect(shape.borderRadius, BorderRadius.circular(12));
          for (final key in [
            'connectionNameField',
            'connectionPortField',
            'connectionTargetField',
            'connectionSniField',
          ]) {
            final finder = find.byKey(Key(key));
            await tester.ensureVisible(finder);
            await tester.pumpAndSettle();
            expect(finder.hitTestable(), findsOneWidget);
            final field = tester.widget<TextField>(finder);
            expect(field.decoration!.filled, isTrue);
            expect(field.decoration!.fillColor, palette.surface);
            expect(field.decoration!.labelText, isNull);
            expect(
              (field.decoration!.enabledBorder! as OutlineInputBorder)
                  .borderRadius,
              BorderRadius.circular(8),
            );
            expect(
              field.decoration!.focusedBorder!.borderSide.color,
              palette.green,
            );
            final rect = tester.getRect(finder);
            expect(rect.left, greaterThanOrEqualTo(0));
            expect(rect.right, lessThanOrEqualTo(size.width));
          }
          expect(
            _value(tester, 'connectionTargetField'),
            VlessRealityHandler.defaultTarget,
          );
          expect(
            _value(tester, 'connectionSniField'),
            VlessRealityHandler.defaultTarget,
          );
          expect(find.byKey(const Key('connectionAdvanced')), findsNothing);
          await _tap(tester, 'connectionFormBack');
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  testWidgets('Windows inactive preserves modal but rejects submission '
      'and hidden clears it', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    addTearDown(() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    final managed = _Managed();
    await tester.pumpWidget(_app(managed, boundary: true, width: 700));
    await tester.pumpAndSettle();
    await _openCreate(tester, quick: true);
    await tester.enterText(find.byKey(const Key('connectionNameField')), 'VPN');
    await _tap(tester, 'createManagedConnectionButton');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.byKey(const Key('connectionEditorDialog')), findsOneWidget);
    expect(
      find.byKey(const Key('connectionCreateConfirmation')),
      findsOneWidget,
    );
    await _tap(tester, 'confirmConnectionCreate');
    expect(managed.creates, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await _tap(tester, 'createManagedConnectionButton');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('connectionEditorDialog')), findsNothing);
    expect(find.byKey(const Key('connectionCreateConfirmation')), findsNothing);
    expect(managed.creates, 0);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });
}
