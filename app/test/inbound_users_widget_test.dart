import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/core/localization/generated/app_localizations.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/features/servers/application/server_connection_controller.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/xray/application/xray_controller.dart';
import 'package:freely/features/xray_connections/application/managed_connections_controller.dart';
import 'package:freely/features/xray_connections/domain/managed_connection.dart';
import 'package:freely/features/xray_connections/presentation/managed_connections_section.dart';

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
  status: ManagedConnectionStatus.configured,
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
  String? addedConnection;
  String? addedName;
  String? deletedUser;
  int exports = 0;
  bool fail = false;
  bool pending = false;
  bool unknown = false;
  @override
  ManagedConnectionsState build() => ManagedConnectionsState(
    records: [
      if (unknown)
        _record.withStatus(ManagedConnectionStatus.unknown)
      else
        _record,
      _other,
    ],
    users: const {
      'saved': [ManagedConnectionUser(id: 'opaque', name: 'Alice')],
    },
    error: pending ? ManagedConnectionError.unconfirmed : null,
  );
  @override
  Future<bool> addUser(
    String connectionId,
    String name, {
    String? sudoPassword,
  }) async {
    addedConnection = connectionId;
    addedName = name;
    if (fail) {
      state = ManagedConnectionsState(
        records: [_record, _other],
        error: ManagedConnectionError.conflict,
      );
    }
    return !fail;
  }

  @override
  Future<bool> deleteUser(
    String connectionId,
    String userId, {
    String? sudoPassword,
  }) async {
    deletedUser = userId;
    return true;
  }

  @override
  Future<String?> exportUser(String connectionId, String userId) async {
    exports++;
    return 'vless://synthetic@example.com:443?security=reality#Alice';
  }
}

final _other = ManagedXrayConnection(
  id: 'other',
  serverId: 1,
  name: 'Second VPN',
  typeId: 'vless-reality',
  port: 9443,
  createdAt: _moment,
  updatedAt: _moment,
  status: ManagedConnectionStatus.configured,
);
Widget _app(
  _Managed managed, {
  String locale = 'en',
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
    theme: AppTheme.dark,
    home: Scaffold(
      body: SingleChildScrollView(
        child: ManagedConnectionsSection(server: _server, key: sectionKey),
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
  testWidgets('unknown inbound allows explicit checked user creation', (
    tester,
  ) async {
    final managed = _Managed()..unknown = true;
    await tester.pumpWidget(_app(managed));
    await tester.pumpAndSettle();
    await _tap(tester, 'openInboundUserCreateButton');
    expect(find.byKey(const Key('inboundUserConnectionField')), findsOneWidget);
    expect(find.text('Saved VPN'), findsWidgets);
    await tester.enterText(
      find.byKey(const Key('inboundUserNameField')),
      'Bob',
    );
    await _tap(tester, 'createInboundUserButton');
    expect(find.byKey(const Key('confirmInboundUserMutation')), findsOneWidget);
    await _tap(tester, 'confirmInboundUserMutation');
    expect(managed.addedConnection, 'saved');
    expect(managed.addedName, 'Bob');
  });

  for (final locale in ['ru', 'en']) {
    testWidgets('user form selects inbound and validates name $locale', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final managed = _Managed();
      await tester.pumpWidget(_app(managed, locale: locale));
      await tester.pumpAndSettle();
      expect(find.text('Alice'), findsOneWidget);
      await _tap(tester, 'openInboundUserCreateButton');
      await _tap(tester, 'createInboundUserButton');
      expect(find.byKey(const Key('inboundUserInputError')), findsOneWidget);
      expect(managed.addedName, isNull);
      await tester.enterText(
        find.byKey(const Key('inboundUserNameField')),
        'Bob',
      );
      await _tap(tester, 'inboundUserConnectionField');
      await tester.tap(find.text('Second VPN · 9443').last);
      await tester.pumpAndSettle();
      await _tap(tester, 'createInboundUserButton');
      expect(
        find.byKey(const Key('inboundUserCreateConfirmation')),
        findsOneWidget,
      );
      expect(managed.addedName, isNull);
      await _tap(tester, 'confirmInboundUserMutation');
      expect(managed.addedConnection, 'other');
      expect(managed.addedName, 'Bob');
      expect(find.byKey(const Key('inboundUserEditorDialog')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('unconfirmed state disables user mutations and export', (
    tester,
  ) async {
    final managed = _Managed()..pending = true;
    await tester.pumpWidget(_app(managed));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const Key('openInboundUserCreateButton')),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const Key('exportInboundUser-saved-opaque')),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const Key('deleteInboundUser-saved-opaque')),
          )
          .onPressed,
      isNull,
    );
  });
  testWidgets('long and control character names never submit', (tester) async {
    final managed = _Managed();
    await tester.pumpWidget(_app(managed));
    await tester.pumpAndSettle();
    await _tap(tester, 'openInboundUserCreateButton');
    for (final name in ['A' * 121, 'Bob\u0007']) {
      await tester.enterText(
        find.byKey(const Key('inboundUserNameField')),
        name,
      );
      await _tap(tester, 'createInboundUserButton');
      expect(find.byKey(const Key('inboundUserInputError')), findsOneWidget);
      expect(
        find.byKey(const Key('inboundUserCreateConfirmation')),
        findsNothing,
      );
      expect(managed.addedName, isNull);
    }
  });
  testWidgets('delete is confirmed and disconnect cancels confirmation', (
    tester,
  ) async {
    final managed = _Managed();
    final connection = _Connection();
    await tester.pumpWidget(_app(managed, connection: connection));
    await tester.pumpAndSettle();
    await _tap(tester, 'deleteInboundUser-saved-opaque');
    await _tap(tester, 'cancelInboundUserMutation');
    expect(managed.deletedUser, isNull);
    await _tap(tester, 'deleteInboundUser-saved-opaque');
    await connection.disconnect();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('inboundUserDeleteConfirmation')),
      findsNothing,
    );
    expect(managed.deletedUser, isNull);
  });
  testWidgets('failed user creation retains draft', (tester) async {
    final managed = _Managed()..fail = true;
    await tester.pumpWidget(_app(managed));
    await tester.pumpAndSettle();
    await _tap(tester, 'openInboundUserCreateButton');
    await tester.enterText(
      find.byKey(const Key('inboundUserNameField')),
      'Bob',
    );
    await _tap(tester, 'createInboundUserButton');
    await _tap(tester, 'confirmInboundUserMutation');
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('inboundUserNameField')))
          .controller!
          .text,
      'Bob',
    );
    expect(find.byKey(const Key('inboundUserInputError')), findsOneWidget);
  });
  testWidgets(
    'export copies only on explicit action and clears dialog on cancel',
    (tester) async {
      final managed = _Managed();
      final key = GlobalKey<ManagedConnectionsSectionState>();
      final copies = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copies.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(_app(managed, sectionKey: key));
      await tester.pumpAndSettle();
      expect(find.textContaining('vless://'), findsNothing);
      await _tap(tester, 'exportInboundUser-saved-opaque');
      expect(managed.exports, 1);
      expect(copies, isEmpty);
      expect(find.byKey(const Key('inboundUserExportLink')), findsOneWidget);
      await _tap(tester, 'copyInboundUserLink');
      expect(copies, hasLength(1));
      key.currentState!.cancelDialogs();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('inboundUserExportDialog')), findsNothing);
      expect(find.textContaining('vless://'), findsNothing);
    },
  );
}
