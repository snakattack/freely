import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/core/localization/generated/app_localizations.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/features/servers/application/server_connection_controller.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/presentation/server_detail_screen.dart';
import 'package:freely/features/xray/application/xray_controller.dart';
import 'package:freely/features/xray_connections/application/managed_connections_controller.dart';
import 'package:freely/features/xray_connections/domain/managed_connection.dart';
import 'package:freely/features/xray_connections/presentation/managed_connections_section.dart';

final _moment = DateTime.utc(2026);
final ServerConnectionTarget _target = (serverId: 1, updatedAt: _moment);
final _server = Server(
  id: 1,
  name: 'Сервер с длинным названием и английским текстом Synthetic node',
  ip: '2001:db8:1234:5678:abcd:ef01:2345:6789',
  port: 22,
  user: 'synthetic-operator-with-a-long-name',
  authMethod: ServerAuthMethod.ssh,
  createdAt: _moment,
  updatedAt: _moment,
);

final _records = List<ManagedXrayConnection>.generate(
  6,
  (index) => ManagedXrayConnection(
    id: 'synthetic-$index',
    serverId: _server.id,
    name:
        'Длинное название сохранённого подключения $index '
        'with several words and additional localized text',
    typeId: index.isEven ? 'vless-reality' : 'unsupported-synthetic',
    port: 443 + index,
    createdAt: _moment,
    updatedAt: _moment,
    status: index.isEven
        ? ManagedConnectionStatus.unknown
        : ManagedConnectionStatus.unsupported,
  ),
);

class _OfflineConnection extends ServerConnectionController {
  new() : super(_target);
  @override
  ServerConnectionState build() => const ServerConnectionState();
}

class _OfflineXray extends XrayController {
  new() : super(_target);
  @override
  XrayState build() => const XrayState();
}

class _SavedConnections extends ManagedConnectionsController {
  new() : super(_target);
  @override
  ManagedConnectionsState build() => ManagedConnectionsState(records: _records);
}

void main() {
  for (final width in [320.0, 1440.0]) {
    for (final locale in ['ru', 'en']) {
      for (final dark in [false, true]) {
        testWidgets('server VPN layout $width $locale dark=$dark', (
          tester,
        ) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 560);
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          var edits = 0;
          final theme = dark ? AppTheme.dark : AppTheme.light;
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                serverConnectionControllerProvider(_target)
                    .overrideWith(_OfflineConnection.new),
                xrayControllerProvider(_target).overrideWith(_OfflineXray.new),
                managedConnectionsControllerProvider(_target)
                    .overrideWith(_SavedConnections.new),
              ],
              child: MaterialApp(
                locale: Locale(locale),
                supportedLocales: AppLocalizations.supportedLocales,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                theme: theme,
                home: Scaffold(
                  body: SingleChildScrollView(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 20,
                      ),
                      child: ServerDetailScreen(
                        server: _server,
                        onBack: () {},
                        onEdit: () => edits++,
                        onDelete: () {},
                        vpnConnections: ManagedConnectionsSection(
                          server: _server,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final information = tester.getRect(
            find.byKey(const Key('serverInformationCard')),
          );
          final actions = tester.getRect(
            find.byKey(const Key('serverQuickActionsCard')),
          );
          final sectionFinder = find.byKey(const Key('vpnConnectionsSection'));
          final section = tester.getRect(sectionFinder);
          expect(information.width, closeTo(actions.width, 0.01));
          expect(information.top, closeTo(actions.top, 0.01));
          expect(section.left, closeTo(information.left, 0.01));
          expect(section.right, closeTo(actions.right, 0.01));
          expect(section.width, closeTo(width - 32, 0.01));
          expect(section.top, greaterThan(information.bottom));
          expect(section.top, greaterThan(actions.bottom));
          final l10n = AppLocalizations.of(tester.element(sectionFinder));
          expect(find.text(l10n.vpnConnections), findsOneWidget);
          expect(find.text(l10n.connectionOffline), findsOneWidget);
          expect(find.text(l10n.connectionPrerequisite), findsOneWidget);
          for (final record in _records) {
            final row = tester.getRect(
              find.byKey(Key('connection-${record.id}')),
            );
            expect(row.left, greaterThanOrEqualTo(section.left));
            expect(row.right, lessThanOrEqualTo(section.right));
            expect(find.text(record.name), findsOneWidget);
          }
          final panel = tester.widget<Container>(sectionFinder);
          expect(
            (panel.decoration! as BoxDecoration).color,
            theme.extension<AppPalette>()!.surface,
          );
          final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
          expect(scroll.position.maxScrollExtent, greaterThan(0));
          await tester.ensureVisible(find.byKey(const Key('editServerButton')));
          await tester.tap(find.byKey(const Key('editServerButton')));
          await tester.pumpAndSettle();
          expect(edits, 1);
          final create = find.byKey(const Key('openConnectionCreateButton'));
          await tester.ensureVisible(create);
          await tester.pumpAndSettle();
          final createRect = tester.getRect(create);
          expect(createRect.left, greaterThanOrEqualTo(0));
          expect(createRect.right, lessThanOrEqualTo(width));
          expect(createRect.top, greaterThanOrEqualTo(0));
          expect(createRect.bottom, lessThanOrEqualTo(560));
          final button = tester.widget<FilledButton>(create);
          expect(button.onPressed, isNull);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
