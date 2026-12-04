import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/core/localization/generated/app_localizations.dart';
import 'package:freely/core/ssh/ssh_command_executor.dart';
import 'package:freely/features/servers/application/server_connection_controller.dart';
import 'package:freely/features/servers/application/server_providers.dart';
import 'package:freely/features/servers/application/servers_controller.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';
import 'package:freely/features/servers/domain/server_connection_transport.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/domain/server_repository.dart';
import 'package:freely/features/xray/application/xray_controller.dart';
import 'package:freely/features/xray/domain/xray_deployment.dart';
import 'package:freely/features/xray/presentation/xray_message.dart';

const _secret = 'synthetic-xray-controller-secret';
final _server = Server(
  id: 1,
  name: 'Synthetic',
  ip: '192.0.2.1',
  port: 22,
  user: 'operator',
  authMethod: ServerAuthMethod.password,
  createdAt: DateTime.utc(2026, 10),
  updatedAt: DateTime.utc(2026, 10),
);
final ServerConnectionTarget _target = (
  serverId: 1,
  updatedAt: _server.updatedAt,
);
const _absent = SshCommandResult(exitCode: 0, stdout: 'FREELY_XRAY_ABSENT\n');
const _installed = SshCommandResult(
  exitCode: 0,
  stdout: 'Xray 26.3.27 synthetic\n',
);

class _Storage extends Fake implements ServerRepository {
  int secretReads = 0;
  bool changedPin = false;
  bool refusePinRead = false;
  @override
  Future<List<Server>> listServers() async => [_server];
  @override
  Future<ServerHostKey?> readHostKey(ServerEndpoint endpoint) async {
    if (refusePinRead) throw Exception(_secret);
    return ServerHostKey(
      endpoint: endpoint,
      type: 'ssh-ed25519',
      fingerprint: changedPin
          ? 'SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBA'
          : 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
    );
  }

  @override
  Future<ServerDraft> readServerDraft(
    int id, {
    DateTime? expectedUpdatedAt,
  }) async {
    secretReads++;
    return const ServerDraft(
      name: 'Synthetic',
      ip: '192.0.2.1',
      port: '22',
      user: 'operator',
      authMethod: ServerAuthMethod.password,
      password: _secret,
    );
  }

  @override
  Future<void> close() async {}
}

class _Remote
    implements
        ServerConnectionTransport,
        ServerConnectionSession,
        SshCommandExecutor {
  final doneGate = Completer<void>();
  bool connected = false;
  final answers = <SshCommandResult>[];
  final commands = <String>[];
  final inputs = <String?>[];
  Completer<void>? commandGate;
  Exception? error;
  void Function(int)? onResult;
  @override
  Future<ServerHostKey> probe(ServerEndpoint endpoint) async => ServerHostKey(
    endpoint: endpoint,
    type: 'ssh-ed25519',
    fingerprint: 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
  );
  @override
  Future<ServerConnectionSession> connect({
    required ServerDraft credentials,
    required ServerHostKey trustedHostKey,
    String? passphrase,
  }) async {
    connected = true;
    return this;
  }

  @override
  Future<void> get done => doneGate.future;
  @override
  Future<String?> readOperatingSystem() async => 'Synthetic Linux';
  @override
  Future<ServerRebootOutcome> reboot({String? sudoPassword}) async =>
      ServerRebootOutcome.accepted;
  @override
  Future<void> close() async {
    if (connected && !doneGate.isCompleted) doneGate.complete();
  }

  @override
  Future<SshCommandResult> executeCommand(
    String command, {
    required Duration timeout,
    int maxOutputBytes = 65536,
    Uint8List? stdin,
  }) async {
    commands.add(command);
    inputs.add(stdin == null ? null : utf8.decode(stdin));
    await commandGate?.future;
    if (error case final failure?) throw failure;
    final result = answers.isEmpty ? _absent : answers.removeAt(0);
    onResult?.call(commands.length);
    return result;
  }
}

Future<ProviderContainer> _mount(_Storage storage, _Remote remote) async {
  final container =
      ProviderContainer.test(
          overrides: [
            serverRepositoryFactoryProvider.overrideWithValue(
              () async => storage,
            ),
            serverConnectionTransportFactoryProvider.overrideWithValue(
              () => remote,
            ),
          ],
        )
        ..listen(serversControllerProvider, (_, _) {})
        ..listen(serverConnectionControllerProvider(_target), (_, _) {})
        ..listen(xrayControllerProvider(_target), (_, _) {});
  await container.read(serversControllerProvider.future);
  await container
      .read(serverConnectionControllerProvider(_target).notifier)
      .connect();
  await container.pump();
  await Future<void>.delayed(Duration.zero);
  return container;
}

void main() {
  for (final removing in [false, true]) {
    testWidgets('post-mutation unknown CLI shows unconfirmed outcome '
        'without diagnostics remove=$removing', (tester) async {
      final state = await tester.runAsync(() async {
        final remote = _Remote();
        if (removing) remote.answers.add(_installed);
        final container = await _mount(_Storage(), remote);
        remote.answers.addAll([
          if (removing) _installed else _absent,
          const SshCommandResult(exitCode: 0),
          const SshCommandResult(
            exitCode: 0,
            stdout: 'unrecognized synthetic output',
            stderr: _secret,
          ),
        ]);
        final provider = xrayControllerProvider(_target);
        final controller = container.read(provider.notifier);
        if (removing) {
          await controller.remove(expectedVersion: supportedXrayVersion);
        } else {
          await controller.install();
        }
        return container.read(provider);
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Text(xrayMessage(context, state!)!),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          'The operation outcome is unconfirmed. '
          'Refresh information or reconnect before another action.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining(_secret), findsNothing);
      expect(
        find.textContaining('unrecognized synthetic output'),
        findsNothing,
      );
    });
  }

  for (final removing in [false, true]) {
    for (final failure in ['changed pin', 'storage refusal', 'unknown CLI']) {
      test('submitted mutation keeps unknown after postcheck $failure '
          'remove=$removing', () async {
        final storage = _Storage();
        final remote = _Remote();
        if (removing) remote.answers.add(_installed);
        final container = await _mount(storage, remote);
        final provider = xrayControllerProvider(_target);
        final connection = serverConnectionControllerProvider(_target);
        final controller = container.read(provider.notifier);
        remote.answers.addAll([
          if (removing) _installed else _absent,
          const SshCommandResult(exitCode: 0),
          if (failure == 'unknown CLI')
            const SshCommandResult(
              exitCode: 0,
              stdout: 'unrecognized synthetic output',
              stderr: _secret,
            ),
        ]);
        remote.onResult = (count) {
          if (count != 3) return;
          storage
            ..changedPin = failure == 'changed pin'
            ..refusePinRead = failure == 'storage refusal';
        };
        if (removing) {
          await controller.remove(expectedVersion: supportedXrayVersion);
        } else {
          await controller.install();
        }
        final uncertain = container.read(provider);
        expect(uncertain.presence, XrayPresence.unknown);
        expect(uncertain.version, isNull);
        expect(uncertain.outcome, XrayOutcome.unknown);
        expect(
          uncertain.error,
          failure == 'unknown CLI'
              ? XrayDeploymentError.unknownInstallation
              : XrayDeploymentError.commandFailed,
        );
        expect(uncertain.toString(), isNot(contains(_secret)));
        expect(container.read(connection).connected, isTrue);
        expect(container.read(connection).busy, isFalse);
        final sent = remote.commands.length;
        expect(sent, failure == 'unknown CLI' ? 4 : 3);
        expect(remote.inputs.where((input) => input != null), ['$_secret\n']);
        await container.pump();
        await controller.install();
        await controller.remove(expectedVersion: supportedXrayVersion);
        expect(remote.commands.length, sent);
        storage
          ..changedPin = false
          ..refusePinRead = false;
        remote.onResult = null;
        remote.answers.add(removing ? _absent : _installed);
        await controller.refresh();
        expect(remote.commands.length, sent + 1);
        expect(
          container.read(provider).presence,
          removing ? XrayPresence.absent : XrayPresence.installed,
        );
        expect(container.read(provider).outcome, isNull);
        expect(remote.inputs.where((input) => input != null), ['$_secret\n']);
        expect(storage.secretReads, 2);
      });
    }
  }

  for (final actual in ['absent', 'different version', 'still installed']) {
    test('known postcheck result remains explicit: $actual', () async {
      final removing = actual == 'still installed';
      final remote = _Remote();
      if (removing) remote.answers.add(_installed);
      final container = await _mount(_Storage(), remote);
      final provider = xrayControllerProvider(_target);
      remote.answers.addAll([
        if (removing) _installed else _absent,
        const SshCommandResult(exitCode: 0),
        if (actual == 'absent')
          _absent
        else if (actual == 'different version')
          const SshCommandResult(exitCode: 0, stdout: 'Xray 25.1.1 synthetic\n')
        else
          _installed,
      ]);
      final controller = container.read(provider.notifier);
      if (removing) {
        await controller.remove(expectedVersion: supportedXrayVersion);
      } else {
        await controller.install();
      }
      expect(
        container.read(provider).error,
        actual == 'absent'
            ? XrayDeploymentError.executableUnavailable
            : actual == 'different version'
            ? XrayDeploymentError.installedVersionMismatch
            : XrayDeploymentError.executableStillAvailable,
      );
      expect(container.read(provider).outcome, isNull);
      expect(remote.commands.length, 4);
    });
  }

  test(
    'new live session inspects once without privilege, refresh is explicit',
    () async {
      final storage = _Storage();
      final remote = _Remote()..answers.add(_installed);
      final container = await _mount(storage, remote);
      final provider = xrayControllerProvider(_target);
      expect(container.read(provider).presence, XrayPresence.installed);
      expect(container.read(provider).version, supportedXrayVersion);
      expect(storage.secretReads, 1);
      expect(remote.inputs, [null]);
      await container
          .read(serverConnectionControllerProvider(_target).notifier)
          .connect();
      await container.pump();
      expect(remote.commands.length, 1);
      await container.read(provider.notifier).install();
      expect(remote.commands.length, 1);
      await container.read(provider.notifier).refresh();
      expect(container.read(provider).presence, XrayPresence.absent);
      expect(remote.commands.length, 2);
      expect(storage.secretReads, 1);
    },
  );

  test('unknown discovery never enables automatic installation '
      'or exposes diagnostics', () async {
    final remote = _Remote()
      ..error = const SshCommandException(
        SshCommandError.unconfirmed,
        stderr: _secret,
        submitted: true,
      );
    final storage = _Storage();
    final container = await _mount(storage, remote);
    final provider = xrayControllerProvider(_target);
    expect(container.read(provider).presence, XrayPresence.unknown);
    expect(container.read(provider).error, XrayDeploymentError.commandFailed);
    expect(container.read(provider).outcome, isNull);
    expect(container.read(provider).toString(), isNot(contains(_secret)));
    await container.read(provider.notifier).install();
    expect(remote.commands.length, 1);
    expect(storage.secretReads, 1);
  });

  test('confirmed install publishes only verified version '
      'and reads saved sudo once', () async {
    final storage = _Storage();
    final remote = _Remote();
    final container = await _mount(storage, remote);
    final provider = xrayControllerProvider(_target);
    remote.answers.addAll([
      _absent,
      const SshCommandResult(exitCode: 0),
      _installed,
    ]);
    await container.read(provider.notifier).install();
    expect(container.read(provider).outcome, XrayOutcome.installed);
    expect(container.read(provider).version, supportedXrayVersion);
    expect(storage.secretReads, 2);
    expect(remote.inputs, [null, null, '$_secret\n', null]);
  });

  test(
    'install race preserves different existing version without mutation',
    () async {
      final remote = _Remote();
      final storage = _Storage();
      final container = await _mount(storage, remote);
      remote.answers.add(
        const SshCommandResult(exitCode: 0, stdout: 'Xray 25.1.1 synthetic\n'),
      );
      final provider = xrayControllerProvider(_target);
      await container
          .read(provider.notifier)
          .install(sudoPassword: 'synthetic-override');
      expect(container.read(provider).outcome, XrayOutcome.versionMismatch);
      expect(container.read(provider).version, 'v25.1.1');
      expect(remote.commands.length, 2);
      expect(remote.inputs, [null, null]);
      expect(storage.secretReads, 1);
    },
  );

  test('remove requires displayed version '
      'and verifies absence with transient override', () async {
    final remote = _Remote()..answers.add(_installed);
    final storage = _Storage();
    final container = await _mount(storage, remote);
    final provider = xrayControllerProvider(_target);
    await container.read(provider.notifier).remove(expectedVersion: 'v1.2.3');
    expect(remote.commands.length, 1);
    remote.answers.addAll([
      _installed,
      const SshCommandResult(exitCode: 0),
      _absent,
    ]);
    await container
        .read(provider.notifier)
        .remove(
          expectedVersion: supportedXrayVersion,
          sudoPassword: 'synthetic-override',
        );
    expect(container.read(provider).outcome, XrayOutcome.removed);
    expect(container.read(provider).presence, XrayPresence.absent);
    expect(storage.secretReads, 1);
    expect(remote.inputs, [null, null, 'synthetic-override\n', null]);
  });

  for (final removing in [false, true]) {
    test('pending mutation excludes repeats and late results '
        'after disconnect: remove=$removing', () async {
      final remote = _Remote();
      if (removing) remote.answers.add(_installed);
      final container = await _mount(_Storage(), remote);
      final provider = xrayControllerProvider(_target);
      final controller = container.read(provider.notifier);
      remote.commandGate = Completer<void>();
      final pending = removing
          ? controller.remove(expectedVersion: supportedXrayVersion)
          : controller.install();
      await container.pump();
      await controller.refresh();
      await controller.install();
      await controller.remove(expectedVersion: supportedXrayVersion);
      expect(remote.commands.length, 2);
      await container
          .read(serverConnectionControllerProvider(_target).notifier)
          .disconnect();
      remote.commandGate!.complete();
      await pending;
      expect(container.read(provider).presence, XrayPresence.unknown);
      expect(container.read(provider).version, isNull);
      expect(container.read(provider).outcome, XrayOutcome.unknown);
      expect(remote.commands.length, 2);
    });
  }
}
