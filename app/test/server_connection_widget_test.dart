import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/app/freely_app.dart';
import 'package:freely/app/shell/app_section.dart';
import 'package:freely/app/shell/app_section_controller.dart';
import 'package:freely/core/ssh/ssh_command_executor.dart';
import 'package:freely/core/theme/app_theme.dart';
import 'package:freely/core/theme/theme_controller.dart';
import 'package:freely/features/servers/application/server_connection_controller.dart';
import 'package:freely/features/servers/application/server_providers.dart';
import 'package:freely/features/servers/application/servers_controller.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/servers/domain/server_connection_transport.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/domain/server_repository.dart';
import 'package:freely/features/servers/presentation/server_connection_boundary.dart';
import 'package:freely/features/settings/application/locale_controller.dart';
import 'package:freely/features/xray/domain/xray_deployment.dart';
import 'package:freely/features/xray_connections/application/managed_connections_controller.dart';

import 'support/empty_managed_connection_repository.dart';

const _secret = 'fake-connection-secret-sentinel';
const _passphrase = 'fake-transient-passphrase-sentinel';

Server _server({
  int revision = 1,
  ServerAuthMethod authMethod = ServerAuthMethod.ssh,
}) => Server(
  id: 1,
  name: 'Saved node with a long readable name Русский',
  ip: '2001:db8:1234:5678:abcd:ef01:2345:6789',
  port: 2222,
  user: 'operator',
  authMethod: authMethod,
  createdAt: DateTime.utc(2026, 10),
  updatedAt: DateTime.utc(2026, 10, revision),
);
ServerHostKey _key(Server server) => ServerHostKey(
  endpoint: ServerEndpoint(ip: server.ip, port: server.port),
  type: 'ssh-ed25519',
  fingerprint: 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
);

class _Storage implements ServerRepository {
  new({bool trusted = true, ServerAuthMethod authMethod = ServerAuthMethod.ssh})
    : servers = [_server(authMethod: authMethod)] {
    if (trusted) hostKey = _key(servers.single);
  }
  final List<Server> servers;
  ServerHostKey? hostKey;
  int reads = 0;
  int trusts = 0;
  int deletes = 0;
  int updates = 0;
  int closes = 0;
  Completer<void>? editReadGate;
  Completer<void>? credentialReadGate;
  bool Function()? connectionClosed;
  @override
  Future<List<Server>> listServers() async => List.of(servers);
  @override
  Future<ServerDraft> readServerDraft(
    int id, {
    DateTime? expectedUpdatedAt,
  }) async {
    reads++;
    if (expectedUpdatedAt == null) await editReadGate?.future;
    if (expectedUpdatedAt != null) await credentialReadGate?.future;
    final server = servers.single;
    if (expectedUpdatedAt != null && expectedUpdatedAt != server.updatedAt) {
      throw const ServerRecordChangedException();
    }
    return ServerDraft(
      name: server.name,
      ip: server.ip,
      port: '${server.port}',
      user: server.user,
      authMethod: server.authMethod,
      sshPrivateKey: server.authMethod == ServerAuthMethod.ssh ? _secret : null,
      password: server.authMethod == ServerAuthMethod.password ? _secret : null,
    );
  }

  @override
  Future<ServerHostKey?> readHostKey(ServerEndpoint endpoint) async => hostKey;
  @override
  Future<void> replaceHostKey({
    required int serverId,
    required DateTime expectedUpdatedAt,
    required ServerHostKey expectedHostKey,
    required ServerHostKey hostKey,
  }) async {
    if (this.hostKey == null ||
        !this.hostKey!.matches(expectedHostKey) ||
        this.hostKey!.type != expectedHostKey.type) {
      throw const ServerHostKeyMismatchException();
    }
    if (servers.single.id != serverId ||
        servers.single.updatedAt != expectedUpdatedAt) {
      throw const ServerRecordChangedException();
    }
    trusts++;
    this.hostKey = hostKey;
  }

  @override
  Future<void> trustHostKey({
    required int serverId,
    required DateTime expectedUpdatedAt,
    required ServerHostKey hostKey,
  }) async {
    trusts++;
    this.hostKey = hostKey;
  }

  @override
  Future<Server> addServer(ServerDraft draft) async =>
      throw UnimplementedError();
  @override
  Future<Server> updateServer(int id, ServerDraft draft) async {
    updates++;
    servers[0] = _server(revision: 2);
    return servers.single;
  }

  @override
  Future<void> deleteServer(int id) async {
    if (connectionClosed != null) expect(connectionClosed!(), isTrue);
    deletes++;
    servers.clear();
  }

  @override
  Future<void> close() async => closes++;
}

class _Remote {
  final commandResults = <SshCommandResult>[];
  final commandInputs = <String?>[];
  int commands = 0;
  Completer<void>? commandGate;
  int probes = 0;
  int authentications = 0;
  int reboots = 0;
  int osReads = 0;
  String? operatingSystem = 'Synthetic Linux 1';
  bool osError = false;
  Completer<void>? osGate;
  final sudoPasswords = <String?>[];
  int closes = 0;
  bool requirePassphrase = false;
  bool rawAuthFailure = false;
  bool rawRebootFailure = false;
  bool doneDuringReboot = false;
  ServerConnectionError? connectError;
  ServerHostKey? probedKey;
  ServerConnectionError? rebootError;
  ServerRebootOutcome outcome = ServerRebootOutcome.accepted;
  Completer<void>? probeGate;
  Completer<void>? connectGate;
  Completer<void>? rebootGate;
  Completer<void>? closeGate;
  final transports = <_Transport>[];
  _Transport create() {
    final result = _Transport(this);
    transports.add(result);
    return result;
  }

  bool get closed => transports.every((transport) => transport.closed);
  _Session get session => transports.last.session!;
}

class _Transport implements ServerConnectionTransport {
  new(this.remote);
  final _Remote remote;
  _Session? session;
  bool closed = false;
  @override
  Future<ServerHostKey> probe(ServerEndpoint endpoint) async {
    remote.probes++;
    await remote.probeGate?.future;
    return remote.probedKey ??
        ServerHostKey(
          endpoint: endpoint,
          type: 'ssh-ed25519',
          fingerprint: 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        );
  }

  @override
  Future<ServerConnectionSession> connect({
    required ServerDraft credentials,
    required ServerHostKey trustedHostKey,
    String? passphrase,
  }) async {
    remote.authentications++;
    expect(
      credentials.sshPrivateKey,
      credentials.authMethod == ServerAuthMethod.ssh ? _secret : null,
    );
    expect(
      credentials.password,
      credentials.authMethod == ServerAuthMethod.password ? _secret : null,
    );
    await remote.connectGate?.future;
    if (remote.rawAuthFailure) throw StateError(_secret);
    if (remote.connectError != null) {
      throw ServerConnectionException(remote.connectError!);
    }
    if (remote.requirePassphrase && passphrase == null) {
      throw const ServerConnectionException(
        ServerConnectionError.passphraseRequired,
      );
    }
    if (remote.requirePassphrase && passphrase != _passphrase) {
      throw const ServerConnectionException(
        ServerConnectionError.invalidPassphrase,
      );
    }
    final result = _Session(remote);
    session = result;
    if (closed) await result.close();
    return result;
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    remote.closes++;
    await session?.close();
    await remote.closeGate?.future;
  }
}

class _Session implements ServerConnectionSession, SshCommandExecutor {
  new(this.remote);
  final _Remote remote;
  final _done = Completer<void>();
  @override
  Future<SshCommandResult> executeCommand(
    String command, {
    required Duration timeout,
    int maxOutputBytes = 65536,
    Uint8List? stdin,
  }) async {
    remote.commands++;
    remote.commandInputs.add(stdin == null ? null : utf8.decode(stdin));
    await remote.commandGate?.future;
    return remote.commandResults.isEmpty
        ? const SshCommandResult(exitCode: 0, stdout: 'FREELY_XRAY_ABSENT\n')
        : remote.commandResults.removeAt(0);
  }

  @override
  Future<void> get done => _done.future;
  @override
  Future<String?> readOperatingSystem() async {
    remote.osReads++;
    await remote.osGate?.future;
    if (remote.osError) throw StateError(_secret);
    return remote.operatingSystem;
  }

  @override
  Future<ServerRebootOutcome> reboot({String? sudoPassword}) async {
    remote.reboots++;
    remote.sudoPasswords.add(sudoPassword);
    if (remote.doneDuringReboot) await close();
    await remote.rebootGate?.future;
    if (remote.rawRebootFailure) throw StateError(_secret);
    if (remote.rebootError != null) {
      throw ServerConnectionException(remote.rebootError!);
    }
    return remote.outcome;
  }

  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
  }
}

Future<ProviderContainer> _mount(
  WidgetTester tester,
  _Storage storage,
  _Remote remote, {
  Size size = const Size(1440, 900),
  LocalePreference locale = LocalePreference.english,
  ThemeMode theme = ThemeMode.light,
  bool open = true,
  bool settle = true,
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
        serverRepositoryFactoryProvider.overrideWithValue(() async => storage),
        serverConnectionTransportFactoryProvider.overrideWithValue(
          remote.create,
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
  if (open) await _tap(tester, 'serverCard-1', settle: settle);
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

OutlinedButton _action(WidgetTester tester, String key) =>
    tester.widget<OutlinedButton>(
      find.descendant(
        of: find.byKey(Key(key)),
        matching: find.byType(OutlinedButton),
      ),
    );
Future<void> _dispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pumpAndSettle();
}

void _noSecrets() => expect(
  find.byWidgetPredicate(
    (widget) =>
        widget is Text &&
        (widget.data?.contains(_secret) == true ||
            widget.data?.contains(_passphrase) == true),
  ),
  findsNothing,
);

void main() {
  for (final cancel in [false, true]) {
    testWidgets(
      'changed fingerprint requires explicit replacement cancel=$cancel',
      (tester) async {
        final storage = _Storage();
        final previous = storage.hostKey!;
        final candidate = ServerHostKey(
          endpoint: previous.endpoint,
          type: 'ssh-rsa',
          fingerprint: 'SHA256:${'B' * 42}A',
        );
        final remote = _Remote()..probedKey = candidate;
        await _mount(tester, storage, remote);
        expect(find.text('Server key changed'), findsOneWidget);
        expect(find.text(previous.fingerprint), findsOneWidget);
        expect(find.text(candidate.fingerprint), findsOneWidget);
        expect(storage.reads, 0);
        expect(remote.authentications, 0);
        if (cancel) {
          await _tap(tester, 'cancelHostKeyTrust');
          expect(storage.hostKey, previous);
          expect(storage.trusts, 0);
          expect(remote.authentications, 0);
        } else {
          await _tap(tester, 'confirmHostKeyTrust');
          expect(storage.hostKey!.fingerprint, candidate.fingerprint);
          expect(remote.authentications, 1);
          expect(find.text('Connected'), findsOneWidget);
        }
        await _dispose(tester);
      },
    );
  }
  testWidgets('server refresh reads OS then Xray and preserves disconnect', (
    tester,
  ) async {
    final storage = _Storage();
    final remote = _Remote();
    await _mount(tester, storage, remote);
    remote.operatingSystem = 'Synthetic Linux 2';
    remote.commandResults.add(
      const SshCommandResult(exitCode: 0, stdout: 'Xray 26.3.27 synthetic\n'),
    );
    await _tap(tester, 'refreshServerDataButton');
    expect(find.text('Synthetic Linux 2'), findsOneWidget);
    expect(find.text('v26.3.27'), findsOneWidget);
    expect(remote.authentications, 1);
    expect(storage.reads, 1);
    expect(remote.osReads, 2);
    expect(find.byKey(const Key('refreshXrayButton')), findsNothing);
    remote.osGate = Completer<void>();
    await _tap(tester, 'refreshServerDataButton', settle: false);
    expect(find.byKey(const Key('serverDataRefreshProgress')), findsOneWidget);
    expect(_action(tester, 'refreshServerDataButton').onPressed, isNull);
    expect(_action(tester, 'serverConnectionButton').onPressed, isNotNull);
    final commands = remote.commands;
    await _tap(tester, 'serverConnectionButton', settle: false);
    remote.osGate!.complete();
    await tester.pumpAndSettle();
    expect(remote.commands, commands);
    expect(find.text('Disconnected'), findsOneWidget);
    expect(find.text('Synthetic Linux 2'), findsNothing);
    await _dispose(tester);
  });
  testWidgets('Windows visible inactive preserves connection '
      'and blocks reboot confirmation', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final storage = _Storage();
    final remote = _Remote();
    await _mount(tester, storage, remote);
    await _tap(tester, 'restartServerButton');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(remote.closed, isFalse);
    await _tap(tester, 'confirmServerReboot');
    expect(remote.reboots, 0);
    expect(remote.sudoPasswords, isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 30));
    expect(remote.authentications, 1);
    expect(find.text('Connected'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pumpAndSettle();
    expect(remote.closed, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(remote.authentications, 1);
    await _dispose(tester);
    debugDefaultTargetPlatformOverride = null;
  });
  testWidgets('Windows inactive retains pending authentication', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final storage = _Storage();
    final remote = _Remote()..connectGate = Completer<void>();
    await _mount(tester, storage, remote, settle: false);
    expect(remote.authentications, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(remote.closed, isFalse);
    remote.connectGate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Connected'), findsOneWidget);
    expect(remote.authentications, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _dispose(tester);
    debugDefaultTargetPlatformOverride = null;
  });
  testWidgets('Windows inactive retains trust prompt and hidden clears it', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final storage = _Storage(trusted: false);
    final remote = _Remote();
    await _mount(tester, storage, remote);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('serverHostKeyDialog')), findsOneWidget);
    expect(storage.trusts, 0);
    expect(remote.authentications, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('serverHostKeyDialog')), findsNothing);
    await _dispose(tester);
    debugDefaultTargetPlatformOverride = null;
  });
  for (final locale in [LocalePreference.english, LocalePreference.russian]) {
    for (final removing in [false, true]) {
      testWidgets('Xray confirm cancel and themed locale rebuild '
          'remove=$removing ${locale.name}', (tester) async {
        final storage = _Storage(authMethod: ServerAuthMethod.password);
        final remote = _Remote();
        if (removing) {
          remote.commandResults.add(
            const SshCommandResult(
              exitCode: 0,
              stdout: 'Xray 26.3.27 synthetic\n',
            ),
          );
        }
        final container = await _mount(
          tester,
          storage,
          remote,
          locale: locale,
          size: const Size(320, 740),
        );
        expect(
          find.text(
            removing
                ? supportedXrayVersion
                : locale == LocalePreference.english
                ? 'Not installed'
                : 'Не установлен',
          ),
          findsOneWidget,
        );
        expect(
          _action(
            tester,
            removing ? 'installXrayButton' : 'removeXrayButton',
          ).onPressed,
          isNull,
        );
        expect(remote.commands, 1);
        expect(storage.reads, 1);
        await _tap(tester, removing ? 'removeXrayButton' : 'installXrayButton');
        expect(find.textContaining(supportedXrayVersion), findsWidgets);
        expect(find.textContaining(storage.servers.single.name), findsWidgets);
        final field = tester.widget<TextField>(
          find.byKey(const Key('xraySudoPasswordField')),
        );
        expect(field.obscureText, isTrue);
        expect(field.autocorrect, isFalse);
        expect(field.enableSuggestions, isFalse);
        await tester.enterText(
          find.byKey(const Key('xraySudoPasswordField')),
          'synthetic-local-override',
        );
        container.read(themeModeProvider.notifier).mode = ThemeMode.dark;
        container
            .read(localePreferenceProvider.notifier)
            .preference = locale == LocalePreference.english
            ? LocalePreference.russian
            : LocalePreference.english;
        await tester.pumpAndSettle();
        expect(field.controller!.text, 'synthetic-local-override');
        expect(remote.commands, 1);
        final dialog = tester.widget<AlertDialog>(
          find.byKey(const Key('xrayConfirmationDialog')),
        );
        expect(
          dialog.backgroundColor,
          Theme.of(
            tester.element(find.byKey(const Key('xrayConfirmationDialog'))),
          ).extension<AppPalette>()!.surface,
        );
        if (removing) {
          expect(
            find.textContaining(
              locale == LocalePreference.english ? 'журналы' : 'logs',
            ),
            findsOneWidget,
          );
        }
        await _tap(tester, 'cancelXrayAction');
        expect(field.controller!.text, isEmpty);
        expect(remote.commands, 1);
        expect(storage.reads, 1);
        _noSecrets();
        await _dispose(tester);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final removing in [false, true]) {
    testWidgets(
      'Xray confirmed action shows verified result remove=$removing',
      (tester) async {
        final storage = _Storage(authMethod: ServerAuthMethod.password);
        final remote = _Remote();
        if (removing) {
          remote.commandResults.add(
            const SshCommandResult(
              exitCode: 0,
              stdout: 'Xray 26.3.27 synthetic\n',
            ),
          );
        }
        await _mount(tester, storage, remote);
        await _tap(tester, removing ? 'removeXrayButton' : 'installXrayButton');
        remote.commandResults.addAll([
          SshCommandResult(
            exitCode: 0,
            stdout: removing
                ? 'Xray 26.3.27 synthetic\n'
                : 'FREELY_XRAY_ABSENT\n',
          ),
          const SshCommandResult(exitCode: 0),
          SshCommandResult(
            exitCode: 0,
            stdout: removing
                ? 'FREELY_XRAY_ABSENT\n'
                : 'Xray 26.3.27 synthetic\n',
          ),
        ]);
        await _tap(tester, 'confirmXrayAction');
        expect(
          find.text(removing ? 'Not installed' : supportedXrayVersion),
          findsOneWidget,
        );
        expect(
          find.text(
            removing
                ? 'Xray removal confirmed.'
                : 'Xray installation confirmed.',
          ),
          findsOneWidget,
        );
        expect(storage.reads, 2);
        expect(remote.commandInputs, [null, null, '$_secret\n', null]);
        expect(remote.commands, 4);
        _noSecrets();
        await _dispose(tester);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final ending in ['background', 'revision', 'disconnect', 'navigation']) {
    testWidgets('Xray confirmation revoked on $ending without privilege IO', (
      tester,
    ) async {
      final storage = _Storage(authMethod: ServerAuthMethod.password);
      final remote = _Remote();
      final container = await _mount(tester, storage, remote);
      await _tap(tester, 'installXrayButton');
      final field = tester.widget<TextField>(
        find.byKey(const Key('xraySudoPasswordField')),
      );
      await tester.enterText(
        find.byKey(const Key('xraySudoPasswordField')),
        'synthetic-cancel-secret',
      );
      if (ending == 'background') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pumpAndSettle();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      }
      if (ending == 'revision') {
        storage.servers[0] = _server(
          revision: 2,
          authMethod: ServerAuthMethod.password,
        );
        await container.read(serversControllerProvider.notifier).retry();
      }
      if (ending == 'disconnect') {
        await container
            .read(
              serverConnectionControllerProvider((
                serverId: 1,
                updatedAt: storage.servers.single.updatedAt,
              )).notifier,
            )
            .disconnect();
      }
      if (ending == 'navigation') {
        container.read(appSectionProvider.notifier).section =
            AppSection.connections;
      }
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('xrayConfirmationDialog')), findsNothing);
      expect(field.controller!.text, isEmpty);
      expect(storage.reads, 1);
      expect(remote.commands, 1);
      expect(remote.closed, isTrue);
      await _dispose(tester);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'Xray pending keeps disconnect and back available, disables mutations',
    (tester) async {
      final storage = _Storage();
      final remote = _Remote();
      await _mount(tester, storage, remote);
      await _tap(tester, 'installXrayButton');
      remote.commandGate = Completer<void>();
      await _tap(tester, 'confirmXrayAction', settle: false);
      expect(find.byKey(const Key('xrayProgress')), findsOneWidget);
      expect(
        find.byKey(const Key('xrayInstallActionProgress')),
        findsOneWidget,
      );
      expect(find.text('Installing Xray…'), findsWidgets);
      expect(find.text('Disconnect'), findsOneWidget);
      for (final action in [
        'restartServerButton',
        'editServerButton',
        'deleteServerButton',
        'installXrayButton',
        'removeXrayButton',
        'refreshServerDataButton',
      ]) {
        expect(_action(tester, action).onPressed, isNull);
      }
      expect(_action(tester, 'serverConnectionButton').onPressed, isNotNull);
      await _tap(tester, 'serverConnectionButton');
      expect(find.textContaining('outcome is unconfirmed'), findsOneWidget);
      remote.commandGate!.complete();
      await tester.pumpAndSettle();
      expect(remote.commands, 2);
      expect(find.textContaining('outcome is unconfirmed'), findsOneWidget);
      await _dispose(tester);
      expect(tester.takeException(), isNull);
    },
  );

  for (final locale in [LocalePreference.english, LocalePreference.russian]) {
    testWidgets(
      'OS display local sudo input and theme retain data ${locale.name}',
      (tester) async {
        final storage = _Storage();
        final remote = _Remote();
        final container = await _mount(tester, storage, remote, locale: locale);
        expect(find.text('Synthetic Linux 1'), findsOneWidget);
        expect(remote.osReads, 1);
        await _tap(tester, 'restartServerButton');
        final field = tester.widget<TextField>(
          find.byKey(const Key('serverSudoPasswordField')),
        );
        expect(field.obscureText, isTrue);
        expect(field.enableSuggestions, isFalse);
        expect(field.autocorrect, isFalse);
        const password = '  fake-local-sudo-password  ';
        await tester.enterText(
          find.byKey(const Key('serverSudoPasswordField')),
          password,
        );
        container.read(themeModeProvider.notifier).mode = ThemeMode.dark;
        container
            .read(localePreferenceProvider.notifier)
            .preference = locale == LocalePreference.english
            ? LocalePreference.russian
            : LocalePreference.english;
        await tester.pumpAndSettle();
        expect(field.controller!.text, password);
        expect(remote.osReads, 1);
        expect(
          find.byWidgetPredicate(
            (widget) => widget is Text && widget.data == password,
          ),
          findsNothing,
        );
        await _tap(tester, 'confirmServerReboot');
        expect(remote.sudoPasswords, [password]);
        expect(field.controller!.text, isEmpty);
        expect(storage.reads, 1);
        expect(remote.reboots, 1);
        _noSecrets();
        await _dispose(tester);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'cancel clears local sudo override and never rereads saved credentials',
    (tester) async {
      final storage = _Storage(authMethod: ServerAuthMethod.password);
      final remote = _Remote();
      await _mount(tester, storage, remote, size: const Size(320, 740));
      await _tap(tester, 'restartServerButton');
      final field = tester.widget<TextField>(
        find.byKey(const Key('serverSudoPasswordField')),
      );
      await tester.enterText(
        find.byKey(const Key('serverSudoPasswordField')),
        'fake-cancelled-sudo',
      );
      await _tap(tester, 'cancelServerReboot');
      expect(field.controller!.text, isEmpty);
      expect(remote.reboots, 0);
      expect(storage.reads, 1);
      await _tap(tester, 'restartServerButton');
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('serverSudoPasswordField')))
            .controller!
            .text,
        isEmpty,
      );
      await _tap(tester, 'confirmServerReboot');
      expect(storage.reads, 2);
      expect(remote.sudoPasswords, [_secret]);
      expect(remote.reboots, 1);
      await _dispose(tester);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'metadata failure preserves connected actions without exposing raw data',
    (tester) async {
      final storage = _Storage();
      final remote = _Remote()..osError = true;
      await _mount(tester, storage, remote);
      expect(find.text('Connected'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('serverOperatingSystemRow')),
          matching: find.text('No data'),
        ),
        findsOneWidget,
      );
      expect(_action(tester, 'restartServerButton').onPressed, isNotNull);
      _noSecrets();
      await _dispose(tester);
    },
  );
  for (final leave in ['back', 'background']) {
    testWidgets('pending metadata cleanup on $leave discards late name', (
      tester,
    ) async {
      final storage = _Storage();
      final remote = _Remote()..osGate = Completer<void>();
      await _mount(tester, storage, remote, settle: false);
      expect(
        find.byKey(const Key('serverConnectionPreloader')),
        findsOneWidget,
      );
      expect(_action(tester, 'restartServerButton').onPressed, isNull);
      if (leave == 'back') {
        await _tap(tester, 'allServersButton');
      } else {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pumpAndSettle();
      }
      remote.osGate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Synthetic Linux 1'), findsNothing);
      expect(remote.closed, isTrue);
      expect(remote.reboots, 0);
      if (leave == 'background') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      }
      await _dispose(tester);
    });
  }

  testWidgets('bootstrap list and provider build have no IO; '
      'each new detail entry connects once', (tester) async {
    final storage = _Storage();
    final remote = _Remote();
    final container = await _mount(tester, storage, remote, open: false);
    final provider = serverConnectionControllerProvider((
      serverId: 1,
      updatedAt: storage.servers.single.updatedAt,
    ));
    final subscription = container.listen(provider, (_, _) {});
    expect(container.read(provider).phase, ServerConnectionPhase.idle);
    expect(remote.authentications + remote.probes + storage.reads, 0);
    await _tap(tester, 'serverCard-1');
    expect(remote.authentications, 1);
    expect(find.text('Connected'), findsOneWidget);
    await tester.pump(const Duration(seconds: 30));
    expect(remote.reboots, 0);
    expect(remote.authentications, 1);
    await _tap(tester, 'allServersButton');
    expect(remote.closed, isTrue);
    await _tap(tester, 'serverCard-1');
    expect(remote.authentications, 2);
    subscription.close();
    _noSecrets();
    await _dispose(tester);
    expect(tester.takeException(), isNull);
  });

  for (final probe in [false, true]) {
    testWidgets(
      'pending ${probe ? 'probe' : 'auth'} has palette semantic preloader '
      'and cancellation',
      (tester) async {
        final storage = _Storage(trusted: !probe);
        final remote = _Remote();
        final gate = Completer<void>();
        if (probe) {
          remote.probeGate = gate;
        } else {
          remote.connectGate = gate;
        }
        await _mount(tester, storage, remote, settle: false);
        final finder = find.byKey(const Key('serverConnectionPreloader'));
        final loader = tester.widget<LinearProgressIndicator>(finder);
        final palette = Theme.of(tester.element(finder))
            .extension<AppPalette>()!;
        expect(loader.color, palette.green);
        expect(loader.backgroundColor, palette.greenSurface);
        expect(loader.semanticsLabel, 'Connecting…');
        expect(find.text('Connecting…'), findsOneWidget);
        await _tap(tester, 'serverConnectionButton');
        gate.complete();
        await tester.pumpAndSettle();
        expect(remote.closed, isTrue);
        expect(find.text('Connected'), findsNothing);
        expect(find.byKey(const Key('serverHostKeyDialog')), findsNothing);
        expect(remote.reboots, 0);
        await _dispose(tester);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'locale and theme preserve pending connection without duplicate attempts',
    (tester) async {
      final storage = _Storage();
      final remote = _Remote()..connectGate = Completer<void>();
      final container = await _mount(tester, storage, remote, settle: false);
      container.read(localePreferenceProvider.notifier).preference =
          LocalePreference.russian;
      container.read(themeModeProvider.notifier).mode = ThemeMode.dark;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(remote.authentications, 1);
      expect(
        find.byKey(const Key('serverConnectionPreloader')),
        findsOneWidget,
      );
      remote.connectGate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Подключён'), findsOneWidget);
      expect(remote.authentications, 1);
      await _dispose(tester);
      expect(tester.takeException(), isNull);
    },
  );

  for (final cancel in ['button', 'barrier', 'back']) {
    testWidgets('first trust $cancel does not write pin or authenticate', (
      tester,
    ) async {
      final storage = _Storage(trusted: false);
      final remote = _Remote();
      await _mount(tester, storage, remote);
      expect(find.byKey(const Key('serverHostKeyDialog')), findsOneWidget);
      expect(find.textContaining('SHA256:'), findsOneWidget);
      expect(find.text('ssh-ed25519'), findsOneWidget);
      expect(remote.closed, isTrue);
      expect(storage.reads, 0);
      if (cancel == 'button') {
        await _tap(tester, 'cancelHostKeyTrust');
      } else if (cancel == 'barrier') {
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
      } else {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      expect(storage.trusts, 0);
      expect(remote.authentications, 0);
      expect(find.byKey(const Key('serverHostKeyDialog')), findsNothing);
      await tester.pump(const Duration(seconds: 30));
      expect(remote.probes, 1);
      await _dispose(tester);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'trust prompt survives locale/theme and only explicit trust authenticates',
    (tester) async {
      final storage = _Storage(trusted: false);
      final remote = _Remote();
      final container = await _mount(tester, storage, remote);
      container.read(localePreferenceProvider.notifier).preference =
          LocalePreference.russian;
      container.read(themeModeProvider.notifier).mode = ThemeMode.dark;
      await tester.pumpAndSettle();
      expect(remote.probes, 1);
      expect(find.byKey(const Key('serverHostKeyDialog')), findsOneWidget);
      await _tap(tester, 'confirmHostKeyTrust');
      expect(storage.trusts, 1);
      expect(remote.authentications, 1);
      expect(find.text('Подключён'), findsOneWidget);
      await _dispose(tester);
      expect(tester.takeException(), isNull);
    },
  );

  for (final raw in [false, true]) {
    testWidgets('safe auth failure and manual retry: raw=$raw', (tester) async {
      final storage = _Storage();
      final remote = _Remote()
        ..rawAuthFailure = raw
        ..connectError = raw ? null : ServerConnectionError.hostKeyMismatch;
      final container = await _mount(tester, storage, remote);
      expect(find.byKey(const Key('serverConnectionError')), findsOneWidget);
      expect(find.text('Connected'), findsNothing);
      expect(storage.trusts, 0);
      container.read(localePreferenceProvider.notifier).preference =
          LocalePreference.russian;
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 20));
      expect(remote.authentications, 1);
      _noSecrets();
      remote
        ..rawAuthFailure = false
        ..connectError = null;
      await _tap(tester, 'serverConnectionButton');
      expect(remote.authentications, 2);
      expect(find.text('Подключён'), findsOneWidget);
      await _dispose(tester);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('transient passphrase stays obscured through rebuild and retry', (
    tester,
  ) async {
    final storage = _Storage();
    final remote = _Remote()..requirePassphrase = true;
    final container = await _mount(tester, storage, remote);
    final field = tester.widget<TextField>(
      find.byKey(const Key('serverPassphraseField')),
    );
    expect(field.obscureText, isTrue);
    expect(field.autocorrect, isFalse);
    expect(field.enableSuggestions, isFalse);
    await tester.enterText(
      find.byKey(const Key('serverPassphraseField')),
      'fake incorrect',
    );
    container.read(localePreferenceProvider.notifier).preference =
        LocalePreference.russian;
    container.read(themeModeProvider.notifier).mode = ThemeMode.dark;
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('serverPassphraseField')))
          .controller
          ?.text,
      'fake incorrect',
    );
    expect(remote.authentications, 1);
    await _tap(tester, 'submitPassphrase');
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('serverPassphraseField')))
          .controller
          ?.text,
      isEmpty,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('serverPassphraseDialog')),
        matching: find.textContaining('Неверная парольная фраза'),
      ),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const Key('serverPassphraseField')),
      _passphrase,
    );
    await _tap(tester, 'submitPassphrase');
    expect(find.byKey(const Key('serverPassphraseDialog')), findsNothing);
    expect(find.text('Подключён'), findsOneWidget);
    expect(remote.authentications, 3);
    _noSecrets();
    await _dispose(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('passphrase cancel discards input without auto retry', (
    tester,
  ) async {
    final storage = _Storage();
    final remote = _Remote()..requirePassphrase = true;
    await _mount(tester, storage, remote);
    await tester.enterText(
      find.byKey(const Key('serverPassphraseField')),
      _passphrase,
    );
    await _tap(tester, 'cancelPassphrase');
    expect(find.byKey(const Key('serverPassphraseField')), findsNothing);
    await tester.pump(const Duration(seconds: 20));
    expect(remote.authentications, 1);
    expect(remote.closed, isTrue);
    _noSecrets();
    await _dispose(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('manual disconnect and session end do not reconnect', (
    tester,
  ) async {
    final storage = _Storage();
    final remote = _Remote();
    await _mount(tester, storage, remote);
    await remote.session.close();
    await tester.pumpAndSettle();
    expect(find.text('Connected'), findsNothing);
    expect(remote.closed, isTrue);
    expect(remote.authentications, 1);
    await _tap(tester, 'serverConnectionButton');
    expect(remote.authentications, 2);
    await _tap(tester, 'serverConnectionButton');
    await tester.pump(const Duration(seconds: 30));
    expect(remote.authentications, 2);
    expect(remote.closed, isTrue);
    await _dispose(tester);
    expect(tester.takeException(), isNull);
  });

  for (final leave in ['edit', 'back', 'section', 'inactive', 'paused']) {
    testWidgets('cleanup on $leave then resume keeps connection stopped', (
      tester,
    ) async {
      final storage = _Storage();
      final remote = _Remote();
      final container = await _mount(tester, storage, remote);
      if (leave == 'edit') {
        await _tap(tester, 'editServerButton');
        expect(find.byKey(const Key('editServerScreen')), findsOneWidget);
      } else if (leave == 'back') {
        await _tap(tester, 'allServersButton');
      } else if (leave == 'section') {
        container.read(appSectionProvider.notifier).section =
            AppSection.connections;
        await tester.pumpAndSettle();
      } else {
        tester.binding.handleAppLifecycleStateChanged(
          leave == 'inactive'
              ? AppLifecycleState.inactive
              : AppLifecycleState.paused,
        );
        await tester.pumpAndSettle();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
      }
      expect(remote.closed, isTrue);
      await tester.pump(const Duration(seconds: 30));
      expect(remote.authentications, 1);
      expect(remote.reboots, 0);
      await _dispose(tester);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'edit return is a new entry including cancelled pending edit read',
    (tester) async {
      final storage = _Storage();
      final remote = _Remote();
      await _mount(tester, storage, remote);
      storage.editReadGate = Completer<void>();
      await _tap(tester, 'editServerButton', settle: false);
      expect(remote.closed, isTrue);
      await _tap(tester, 'cancelServerEditLoad');
      expect(remote.authentications, 1);
      storage.editReadGate!.complete();
      await tester.pumpAndSettle();
      expect(remote.authentications, 2);
      expect(find.text('Connected'), findsOneWidget);
      await _tap(tester, 'editServerButton');
      await _tap(tester, 'saveServerButton');
      expect(storage.updates, 1);
      expect(remote.authentications, 3);
      await _dispose(tester);
      expect(tester.takeException(), isNull);
    },
  );

  for (final change in ['revision', 'removed']) {
    testWidgets(
      'record $change closes old session without automatic replacement',
      (tester) async {
        final storage = _Storage();
        final remote = _Remote();
        final container = await _mount(tester, storage, remote);
        if (change == 'revision') {
          storage.servers[0] = _server(revision: 2);
        } else {
          storage.servers.clear();
        }
        await container.read(serversControllerProvider.notifier).retry();
        await tester.pumpAndSettle();
        expect(remote.closed, isTrue);
        expect(remote.authentications, 1);
        expect(find.text('Connected'), findsNothing);
        if (change == 'revision') {
          await _tap(tester, 'serverConnectionButton');
          expect(remote.authentications, 2);
        }
        await _dispose(tester);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'delete cancel preserves session; confirmation waits for cleanup before DB',
    (tester) async {
      final storage = _Storage();
      final remote = _Remote();
      storage.connectionClosed = () => remote.closed;
      await _mount(tester, storage, remote);
      await _tap(tester, 'deleteServerButton');
      await _tap(tester, 'cancelDeleteServer');
      expect(remote.closed, isFalse);
      remote.closeGate = Completer<void>();
      await _tap(tester, 'deleteServerButton');
      await _tap(tester, 'confirmDeleteServer', settle: false);
      expect(storage.deletes, 0);
      expect(_action(tester, 'deleteServerButton').onPressed, isNull);
      expect(
        tester
            .widget<TextButton>(find.byKey(const Key('allServersButton')))
            .onPressed,
        isNull,
      );
      remote.closeGate!.complete();
      await tester.pumpAndSettle();
      expect(storage.deletes, 1);
      expect(find.text('No servers yet'), findsOneWidget);
      await _dispose(tester);
      expect(tester.takeException(), isNull);
    },
  );

  for (final cancel in ['button', 'barrier', 'back']) {
    testWidgets('reboot confirmation $cancel preserves live connection '
        'and sends no command', (tester) async {
      final storage = _Storage();
      final remote = _Remote();
      await _mount(tester, storage, remote);
      await _tap(tester, 'restartServerButton');
      expect(find.byKey(const Key('serverRebootDialog')), findsOneWidget);
      expect(find.textContaining(storage.servers.single.name), findsWidgets);
      if (cancel == 'button') {
        await _tap(tester, 'cancelServerReboot');
      } else if (cancel == 'barrier') {
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
      } else {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      expect(remote.reboots, 0);
      expect(remote.closed, isFalse);
      expect(find.text('Connected'), findsOneWidget);
      expect(find.byKey(const Key('serverRebootDialog')), findsNothing);
      await _dispose(tester);
      expect(tester.takeException(), isNull);
    });
  }

  for (final outcome in ServerRebootOutcome.values) {
    testWidgets('confirmed reboot ${outcome.name} is not verified completion '
        'or auto retry', (tester) async {
      final storage = _Storage();
      final remote = _Remote()
        ..outcome = outcome
        ..doneDuringReboot = true;
      await _mount(tester, storage, remote);
      await _tap(tester, 'restartServerButton');
      await _tap(tester, 'confirmServerReboot');
      expect(remote.reboots, 1);
      expect(remote.closed, isTrue);
      expect(
        find.textContaining(
          outcome == ServerRebootOutcome.accepted
              ? 'request was accepted'
              : 'outcome is unknown',
        ),
        findsOneWidget,
      );
      expect(find.text('Connected'), findsNothing);
      expect(_action(tester, 'restartServerButton').onPressed, isNull);
      await tester.pump(const Duration(seconds: 30));
      expect(remote.reboots, 1);
      expect(remote.authentications, 1);
      _noSecrets();
      await _dispose(tester);
      expect(tester.takeException(), isNull);
    });
  }

  for (final error in [
    ServerConnectionError.rebootRejected,
    ServerConnectionError.rebootUnsupported,
  ]) {
    testWidgets('confirmed reboot safely rejects ${error.name}', (
      tester,
    ) async {
      final storage = _Storage();
      final remote = _Remote()..rebootError = error;
      await _mount(tester, storage, remote);
      await _tap(tester, 'restartServerButton');
      await _tap(tester, 'confirmServerReboot');
      expect(find.byKey(const Key('serverConnectionError')), findsOneWidget);
      expect(find.byKey(const Key('serverRebootOutcome')), findsNothing);
      expect(remote.reboots, 1);
      expect(remote.closed, isTrue);
      _noSecrets();
      await _dispose(tester);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'pending reboot blocks duplicate prompts/edit/delete; stop waiting ignores late result',
    (tester) async {
      final storage = _Storage();
      final remote = _Remote()..rebootGate = Completer<void>();
      await _mount(tester, storage, remote);
      final callback = _action(tester, 'restartServerButton').onPressed!;
      await _tap(tester, 'restartServerButton');
      callback();
      callback();
      await tester.pumpAndSettle();
      expect(_action(tester, 'restartServerButton').onPressed, isNull);
      expect(find.byKey(const Key('serverRebootDialog')), findsOneWidget);
      await _tap(tester, 'confirmServerReboot', settle: false);
      expect(remote.reboots, 1);
      expect(_action(tester, 'restartServerButton').onPressed, isNull);
      expect(_action(tester, 'editServerButton').onPressed, isNull);
      expect(_action(tester, 'deleteServerButton').onPressed, isNull);
      expect(
        find.byKey(const Key('serverConnectionPreloader')),
        findsOneWidget,
      );
      await _tap(tester, 'serverConnectionButton');
      expect(find.textContaining('outcome is unknown'), findsOneWidget);
      expect(remote.closed, isTrue);
      remote.rebootGate!.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('request was accepted'), findsNothing);
      expect(remote.reboots, 1);
      await _dispose(tester);
      expect(tester.takeException(), isNull);
    },
  );

  for (final exit in ['revision', 'inactive', 'section', 'session']) {
    testWidgets('reboot confirmation invalidated by $exit sends no command', (
      tester,
    ) async {
      final storage = _Storage();
      final remote = _Remote();
      final container = await _mount(tester, storage, remote);
      await _tap(tester, 'restartServerButton');
      if (exit == 'revision') {
        storage.servers[0] = _server(revision: 2);
        await container.read(serversControllerProvider.notifier).retry();
      } else if (exit == 'inactive') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
      } else if (exit == 'section') {
        container.read(appSectionProvider.notifier).section =
            AppSection.connections;
      } else {
        await remote.session.close();
      }
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('serverRebootDialog')), findsNothing);
      expect(remote.reboots, 0);
      expect(remote.closed, isTrue);
      if (exit == 'inactive') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      }
      await _dispose(tester);
      expect(tester.takeException(), isNull);
    });
  }

  for (final exit in ['back', 'inactive', 'section']) {
    testWidgets(
      'late reboot after $exit cannot revive entry or repeat command',
      (tester) async {
        final storage = _Storage();
        final remote = _Remote()..rebootGate = Completer<void>();
        final container = await _mount(tester, storage, remote);
        await _tap(tester, 'restartServerButton');
        await _tap(tester, 'confirmServerReboot', settle: false);
        if (exit == 'back') {
          await _tap(tester, 'allServersButton');
        } else if (exit == 'inactive') {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          await tester.pumpAndSettle();
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        } else {
          container.read(appSectionProvider.notifier).section =
              AppSection.connections;
          await tester.pumpAndSettle();
        }
        remote.rebootGate!.complete();
        await tester.pumpAndSettle();
        expect(remote.closed, isTrue);
        expect(remote.reboots, 1);
        expect(remote.authentications, 1);
        expect(find.textContaining('request was accepted'), findsNothing);
        await _dispose(tester);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('pending auth entry teardown discards late session and secrets', (
    tester,
  ) async {
    final storage = _Storage();
    final remote = _Remote()..connectGate = Completer<void>();
    final container = await _mount(tester, storage, remote, settle: false);
    container.read(appSectionProvider.notifier).section =
        AppSection.connections;
    await tester.pumpAndSettle();
    remote.connectGate!.complete();
    await tester.pumpAndSettle();
    expect(remote.closed, isTrue);
    expect(find.byType(ServerConnectionBoundary), findsNothing);
    expect(remote.reboots, 0);
    _noSecrets();
    await _dispose(tester);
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
        testWidgets('two cards geometry ${locale.name} ${theme.name} '
            '${size.width}x${size.height}', (tester) async {
          final storage = _Storage(trusted: false);
          final remote = _Remote()..requirePassphrase = true;
          await _mount(
            tester,
            storage,
            remote,
            size: size,
            locale: locale,
            theme: theme,
          );
          await _tap(tester, 'confirmHostKeyTrust');
          await tester.enterText(
            find.byKey(const Key('serverPassphraseField')),
            _passphrase,
          );
          await _tap(tester, 'submitPassphrase');
          final information = tester.getRect(
            find.byKey(const Key('serverInformationCard')),
          );
          final actions = tester.getRect(
            find.byKey(const Key('serverQuickActionsCard')),
          );
          final detail = tester.getRect(
            find.byKey(const Key('serverDetailScreen')),
          );
          expect(information.top, closeTo(actions.top, 0.1));
          expect(information.width, closeTo(actions.width, 0.1));
          expect(information.left, closeTo(detail.left, 0.1));
          expect(actions.right, closeTo(detail.right, 0.1));
          expect(
            information.width + actions.width + 14,
            closeTo(detail.width, 0.1),
          );
          expect(detail.right, lessThanOrEqualTo(size.width));
          for (final text in [
            'CPU',
            'RAM',
            'SSD',
            'GiB',
            'Мбит',
            'Uptime',
            'Время работы',
          ]) {
            expect(find.textContaining(text), findsNothing);
          }
          expect(
            find
                .byType(CustomPaint)
                .evaluate()
                .where(
                  (element) => element.widget.toString().contains('Telemetry'),
                ),
            isEmpty,
          );
          expect(
            find.byKey(const Key('serverInformationCard')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('serverQuickActionsCard')),
            findsOneWidget,
          );
          expect(find.text(storage.servers.single.ip), findsOneWidget);
          final copies = tester.widgetList<IconButton>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is IconButton &&
                  widget.tooltip ==
                      (locale == LocalePreference.russian
                          ? 'Копировать IP-адрес'
                          : 'Copy IP address'),
            ),
          );
          expect(copies.single.onPressed, isNull);
          await _tap(tester, 'restartServerButton');
          await _tap(tester, 'cancelServerReboot');
          await _tap(tester, 'serverConnectionButton');
          expect(remote.reboots, 0);
          expect(remote.authentications, 2);
          _noSecrets();
          expect(tester.takeException(), isNull);
          await _dispose(tester);
        });
      }
    }
  }
}
