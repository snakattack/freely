import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/app/shell/app_section.dart';
import 'package:freely/app/shell/app_section_controller.dart';
import 'package:freely/core/theme/theme_controller.dart';
import 'package:freely/features/servers/application/server_providers.dart';
import 'package:freely/features/servers/application/server_state.dart';
import 'package:freely/features/servers/application/servers_controller.dart';
import 'package:freely/features/servers/domain/server_endpoint.dart';
import 'package:freely/features/servers/domain/server_model.dart';
import 'package:freely/features/servers/domain/server_repository.dart';

const _validDraft = ServerDraft(
  name: 'Synthetic node',
  ip: '192.0.2.8',
  port: '443',
  user: 'operator',
  authMethod: ServerAuthMethod.password,
  password: 'fake-secret-sentinel',
);

Server _server(int id) => Server(
  id: id,
  name: 'Synthetic node $id',
  ip: '192.0.2.8',
  port: 443,
  user: 'operator',
  authMethod: ServerAuthMethod.password,
  createdAt: DateTime.utc(2026, 10),
  updatedAt: DateTime.utc(2026, 10),
);

class _TestRepository implements ServerRepository {
  final servers = <Server>[];
  Completer<void>? loadGate;
  Completer<void>? saveGate;
  Completer<void>? editGate;
  Completer<void>? updateGate;
  Completer<void>? deleteGate;
  Completer<void>? pinReadGate;
  Completer<void>? trustGate;
  Exception? pinError;
  int pinReads = 0;
  int trusts = 0;
  Error? loadError;
  Object? saveError;
  Object? editError;
  Object? updateError;
  Object? deleteError;
  Error? closeError;
  int loadCalls = 0;
  int saveCalls = 0;
  int editCalls = 0;
  int updateCalls = 0;
  int deleteCalls = 0;
  int closeCalls = 0;

  @override
  Future<List<Server>> listServers() async {
    loadCalls++;
    await loadGate?.future;
    if (loadError case final Error error) throw error;
    return List.of(servers);
  }

  @override
  Future<Server> addServer(ServerDraft draft) async {
    saveCalls++;
    await saveGate?.future;
    if (saveError case final Error error) throw error;
    if (saveError case final Exception error) throw error;
    final saved = _server(servers.length + 1);
    servers.insert(0, saved);
    return saved;
  }

  @override
  Future<ServerDraft> readServerDraft(
    int id, {
    DateTime? expectedUpdatedAt,
  }) async {
    editCalls++;
    await editGate?.future;
    if (editError case final Error error) throw error;
    if (editError case final Exception error) throw error;
    if (!servers.any((server) => server.id == id)) {
      throw const ServerNotFoundException();
    }
    return _validDraft;
  }

  @override
  Future<Server> updateServer(int id, ServerDraft draft) async {
    updateCalls++;
    await updateGate?.future;
    if (updateError case final Error error) throw error;
    if (updateError case final Exception error) throw error;
    final index = servers.indexWhere((server) => server.id == id);
    if (index == -1) throw const ServerNotFoundException();
    final previous = servers[index];
    final updated = Server(
      id: id,
      name: draft.name.trim(),
      ip: draft.ip.trim(),
      port: int.parse(draft.port.trim()),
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
    deleteCalls++;
    await deleteGate?.future;
    if (deleteError case final Error error) throw error;
    if (deleteError case final Exception error) throw error;
    final index = servers.indexWhere((server) => server.id == id);
    if (index == -1) throw const ServerNotFoundException();
    servers.removeAt(index);
  }

  @override
  Future<ServerHostKey?> readHostKey(ServerEndpoint endpoint) async {
    pinReads++;
    await pinReadGate?.future;
    if (pinError case final Exception error) throw error;
    return null;
  }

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
  }) async {
    trusts++;
    await trustGate?.future;
    if (pinError case final Exception error) throw error;
  }

  @override
  Future<void> close() async {
    closeCalls++;
    if (closeError case final Error error) throw error;
  }
}

ProviderContainer _container(ServerRepositoryFactory factory) =>
    ProviderContainer.test(
      overrides: [serverRepositoryFactoryProvider.overrideWithValue(factory)],
    );

ProviderSubscription<AsyncValue<ServersState>> _listen(
  ProviderContainer container, {
  List<AsyncValue<ServersState>>? events,
}) => container.listen(
  serversControllerProvider,
  (previous, next) => events?.add(next),
  fireImmediately: true,
);

Future<Object> _runOperation(ServersController controller, String operation) =>
    switch (operation) {
      'read' => controller.readServerDraft(4),
      'update' => controller.updateServer(4, _validDraft),
      'delete' => controller.deleteServer(4),
      _ => throw ArgumentError.value(operation),
    };

Matcher _ignoredResult(String operation) => switch (operation) {
  'read' => isA<ServerEditIgnored>(),
  'update' => isA<ServerSaveIgnored>(),
  'delete' => isA<ServerDeleteIgnored>(),
  _ => throw ArgumentError.value(operation),
};

void main() {
  test('app state is independent and never opens storage on home', () async {
    var opens = 0;
    final container = _container(() async {
      opens++;
      return _TestRepository();
    });
    expect(container.read(themeModeProvider), ThemeMode.system);
    expect(container.read(appSectionProvider), AppSection.home);
    container.read(themeModeProvider.notifier).mode = ThemeMode.dark;
    container.read(appSectionProvider.notifier).section =
        AppSection.connections;
    await container.pump();
    expect(container.read(themeModeProvider), ThemeMode.dark);
    expect(container.read(appSectionProvider), AppSection.connections);
    expect(opens, 0);
    final fresh = _container(() async => _TestRepository());
    expect(fresh.read(themeModeProvider), ThemeMode.system);
    expect(fresh.read(appSectionProvider), AppSection.home);
  });

  test('loads once and theme changes keep the session and list', () async {
    final repository = _TestRepository()..servers.add(_server(4));
    var opens = 0;
    final container = _container(() async {
      opens++;
      return repository;
    });
    _listen(container);
    final result = await container.read(serversControllerProvider.future);
    expect(result.servers.single.id, 4);
    expect(result.servers.clear, throwsUnsupportedError);
    container.read(themeModeProvider.notifier).mode = ThemeMode.dark;
    await container.pump();
    expect(opens, 1);
    expect(repository.loadCalls, 1);
    expect(
      container.read(serversControllerProvider).asData?.value,
      same(result),
    );
  });

  test(
    'opening failure is sanitized and only explicit retry reopens',
    () async {
      final repository = _TestRepository();
      var opens = 0;
      final container = _container(() async {
        opens++;
        if (opens == 1) throw StateError('fake-secret-sentinel');
        return repository;
      });
      _listen(container);
      await expectLater(
        container.read(serversControllerProvider.future),
        throwsA(isA<ServerStorageException>()),
      );
      final failed = container.read(serversControllerProvider);
      expect(failed.error, isA<ServerStorageException>());
      expect(failed.error.toString(), isNot(contains('fake-secret-sentinel')));
      expect(failed.stackTrace.toString(), isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(opens, 1);
      await container.read(serversControllerProvider.notifier).retry();
      expect(container.read(serversControllerProvider).hasValue, isTrue);
      expect(opens, 2);
      expect(repository.loadCalls, 1);
    },
  );

  test('list failure retries the same repository with a safe error', () async {
    final repository = _TestRepository()
      ..loadError = StateError('fake-secret-sentinel');
    var opens = 0;
    final container = _container(() async {
      opens++;
      return repository;
    });
    _listen(container);
    await expectLater(
      container.read(serversControllerProvider.future),
      throwsA(isA<ServerStorageException>()),
    );
    expect(
      container.read(serversControllerProvider).stackTrace.toString(),
      isEmpty,
    );
    repository.loadError = null;
    await container.read(serversControllerProvider.notifier).retry();
    expect(container.read(serversControllerProvider).hasValue, isTrue);
    expect(repository.loadCalls, 2);
    expect(opens, 1);
    expect(repository.closeCalls, 0);
  });

  test(
    'retry and save during initial loading do not duplicate operations',
    () async {
      final repository = _TestRepository()..loadGate = Completer<void>();
      final container = _container(() async => repository);
      _listen(container);
      await container.pump();
      expect(container.read(serversControllerProvider).isLoading, isTrue);
      final controller = container.read(serversControllerProvider.notifier);
      await controller.retry();
      expect(await controller.addServer(_validDraft), isA<ServerSaveIgnored>());
      expect(await controller.readServerDraft(4), isA<ServerEditIgnored>());
      expect(
        await controller.updateServer(4, _validDraft),
        isA<ServerSaveIgnored>(),
      );
      expect(await controller.deleteServer(4), isA<ServerDeleteIgnored>());
      expect(repository.loadCalls, 1);
      expect(repository.saveCalls, 0);
      repository.loadGate!.complete();
      await container.read(serversControllerProvider.future);
    },
  );

  test('validation codes stop invalid input before repository IO', () async {
    final repository = _TestRepository();
    final container = _container(() async => repository);
    _listen(container);
    await container.read(serversControllerProvider.future);
    final result = await container
        .read(serversControllerProvider.notifier)
        .addServer(
          const ServerDraft(
            name: '',
            ip: 'invalid',
            port: '65536',
            user: '',
            authMethod: ServerAuthMethod.password,
          ),
        );
    expect(result, isA<ServerSaveValidationFailure>());
    final errors = (result as ServerSaveValidationFailure).errors;
    expect(errors[ServerField.ip], ServerValidationCode.invalidIp);
    expect(errors[ServerField.password], ServerValidationCode.passwordRequired);
    expect(errors.clear, throwsUnsupportedError);
    expect(repository.saveCalls, 0);
    expect(
      container.read(serversControllerProvider).asData?.value.saving,
      isFalse,
    );
  });

  test('one pending save blocks duplicate submission and retry', () async {
    final repository = _TestRepository()..saveGate = Completer<void>();
    final container = _container(() async => repository);
    _listen(container);
    await container.read(serversControllerProvider.future);
    final controller = container.read(serversControllerProvider.notifier);
    final save = controller.addServer(_validDraft);
    expect(
      container.read(serversControllerProvider).asData?.value.saving,
      isTrue,
    );
    expect(await controller.addServer(_validDraft), isA<ServerSaveIgnored>());
    expect(await controller.readServerDraft(4), isA<ServerEditIgnored>());
    expect(
      await controller.updateServer(4, _validDraft),
      isA<ServerSaveIgnored>(),
    );
    expect(await controller.deleteServer(4), isA<ServerDeleteIgnored>());
    await controller.retry();
    expect(repository.loadCalls, 1);
    expect(repository.saveCalls, 1);
    expect(
      repository.editCalls + repository.updateCalls + repository.deleteCalls,
      0,
    );
    repository.saveGate!.complete();
    expect(await save, isA<ServerSaveSuccess>());
    final saved = container.read(serversControllerProvider).asData!.value;
    expect(saved.saving, isFalse);
    expect(saved.servers, hasLength(1));
    expect(repository.saveCalls, 1);
  });

  test('save failure returns safe result and allows another attempt', () async {
    final repository = _TestRepository()
      ..saveError = StateError('fake-secret-sentinel');
    final container = _container(() async => repository);
    _listen(container);
    await container.read(serversControllerProvider.future);
    final controller = container.read(serversControllerProvider.notifier);
    expect(
      await controller.addServer(_validDraft),
      isA<ServerSaveStorageFailure>(),
    );
    final failed = container.read(serversControllerProvider);
    expect(failed.hasError, isFalse);
    expect(failed.asData?.value.saving, isFalse);
    expect(failed.asData?.value.servers, isEmpty);
    repository.saveError = null;
    expect(await controller.addServer(_validDraft), isA<ServerSaveSuccess>());
    expect(repository.saveCalls, 2);
  });

  test('repository validation becomes immutable safe field codes', () async {
    final repository = _TestRepository()
      ..saveError = const ServerValidationException({
        ServerField.ip: ServerValidationCode.invalidIp,
      });
    final container = _container(() async => repository);
    _listen(container);
    await container.read(serversControllerProvider.future);
    final result = await container
        .read(serversControllerProvider.notifier)
        .addServer(_validDraft);
    expect(result, isA<ServerSaveValidationFailure>());
    expect((result as ServerSaveValidationFailure).errors, {
      ServerField.ip: ServerValidationCode.invalidIp,
    });
    expect(
      container.read(serversControllerProvider).asData?.value.saving,
      isFalse,
    );
  });

  test(
    'late successful open after leaving is closed without a list read',
    () async {
      final gate = Completer<ServerRepository>();
      final repository = _TestRepository();
      final container = _container(() => gate.future);
      final events = <AsyncValue<ServersState>>[];
      _listen(container, events: events).close();
      await container.pump();
      final count = events.length;
      gate.complete(repository);
      await container.pump();
      expect(repository.loadCalls, 0);
      expect(repository.closeCalls, 1);
      expect(events, hasLength(count));
    },
  );

  test('late open failure after disposal is ignored safely', () async {
    final gate = Completer<ServerRepository>();
    final container = _container(() => gate.future);
    final events = <AsyncValue<ServersState>>[];
    _listen(container, events: events).close();
    await container.pump();
    final count = events.length;
    gate.completeError(StateError('fake-secret-sentinel'));
    await container.pump();
    expect(events, hasLength(count));
  });

  for (final fails in [false, true]) {
    test(
      'late list completion after disposal is ignored: failure=$fails',
      () async {
        final repository = _TestRepository()
          ..loadGate = Completer<void>()
          ..loadError = fails ? StateError('fake-secret-sentinel') : null;
        final container = _container(() async => repository);
        final events = <AsyncValue<ServersState>>[];
        final subscription = _listen(container, events: events);
        await container.pump();
        expect(repository.loadCalls, 1);
        subscription.close();
        await container.pump();
        final count = events.length;
        expect(repository.closeCalls, 1);
        repository.loadGate!.complete();
        await container.pump();
        expect(events, hasLength(count));
        expect(repository.closeCalls, 1);
      },
    );

    test(
      'disposal defers close through save completion: failure=$fails',
      () async {
        final repository = _TestRepository()
          ..saveGate = Completer<void>()
          ..saveError = fails ? StateError('fake-secret-sentinel') : null;
        final container = _container(() async => repository);
        final subscription = _listen(container);
        await container.read(serversControllerProvider.future);
        final save = container
            .read(serversControllerProvider.notifier)
            .addServer(_validDraft);
        subscription.close();
        await container.pump();
        expect(repository.closeCalls, 0);
        repository.saveGate!.complete();
        expect(
          await save,
          fails ? isA<ServerSaveStorageFailure>() : isA<ServerSaveSuccess>(),
        );
        expect(repository.closeCalls, 1);
        await container.pump();
        expect(repository.closeCalls, 1);
      },
    );
  }

  test('old save cannot publish into the reopened session', () async {
    final oldRepository = _TestRepository()..saveGate = Completer<void>();
    final newRepository = _TestRepository()..servers.add(_server(9));
    var opens = 0;
    final container = _container(
      () async => ++opens == 1 ? oldRepository : newRepository,
    );
    final oldSubscription = _listen(container);
    await container.read(serversControllerProvider.future);
    final save = container
        .read(serversControllerProvider.notifier)
        .addServer(_validDraft);
    oldSubscription.close();
    await container.pump();
    _listen(container);
    final fresh = await container.read(serversControllerProvider.future);
    expect(fresh.servers.single.id, 9);
    oldRepository.saveGate!.complete();
    await save;
    await container.pump();
    expect(
      container.read(serversControllerProvider).asData?.value,
      same(fresh),
    );
    expect(oldRepository.closeCalls, 1);
    expect(newRepository.closeCalls, 0);
    expect(opens, 2);
  });

  test('old open cannot populate or close a newly opened session', () async {
    final gate = Completer<ServerRepository>();
    final oldRepository = _TestRepository();
    final newRepository = _TestRepository()..servers.add(_server(7));
    var opens = 0;
    final container = _container(
      () => ++opens == 1 ? gate.future : Future.value(newRepository),
    );
    _listen(container).close();
    await container.pump();
    _listen(container);
    final fresh = await container.read(serversControllerProvider.future);
    gate.complete(oldRepository);
    await container.pump();
    expect(
      container.read(serversControllerProvider).asData?.value,
      same(fresh),
    );
    expect(oldRepository.closeCalls, 1);
    expect(oldRepository.loadCalls, 0);
    expect(newRepository.closeCalls, 0);
  });

  test(
    'edit read returns a transient draft without changing public metadata',
    () async {
      final repository = _TestRepository()..servers.add(_server(4));
      final events = <AsyncValue<ServersState>>[];
      final container = _container(() async => repository);
      _listen(container, events: events);
      final before = await container.read(serversControllerProvider.future);
      final result = await container
          .read(serversControllerProvider.notifier)
          .readServerDraft(4);
      expect(result, isA<ServerEditSuccess>());
      expect(
        (result as ServerEditSuccess).draft.password,
        _validDraft.password,
      );
      expect(result.draft.sshPrivateKey, isNull);
      expect(repository.editCalls, 1);
      final after = container.read(serversControllerProvider).asData!.value;
      expect(after.servers.single, same(before.servers.single));
      expect(after.busy, isFalse);
      expect(
        events.any((event) => event.asData?.value.loadingDraft == true),
        isTrue,
      );
      expect(events.toString(), isNot(contains('fake-secret-sentinel')));
      expect(
        after.servers.single.toString(),
        isNot(contains('fake-secret-sentinel')),
      );
    },
  );

  test(
    'update replaces one metadata record in place without duplicates',
    () async {
      final repository = _TestRepository()
        ..servers.addAll([_server(8), _server(4), _server(1)]);
      final container = _container(() async => repository);
      _listen(container);
      final before = await container.read(serversControllerProvider.future);
      final result = await container
          .read(serversControllerProvider.notifier)
          .updateServer(4, _validDraft);
      expect(result, isA<ServerSaveSuccess>());
      final after = container.read(serversControllerProvider).asData!.value;
      expect(after.servers.map((server) => server.id), [8, 4, 1]);
      expect(after.servers[0], same(before.servers[0]));
      expect(after.servers[2], same(before.servers[2]));
      expect(after.servers[1].name, _validDraft.name);
      expect(after.servers[1].createdAt, before.servers[1].createdAt);
      expect(after.servers[1].updatedAt, DateTime.utc(2026, 10, 2));
      expect(after.busy, isFalse);
      expect(repository.updateCalls, 1);
      expect(repository.saveCalls, 0);
    },
  );

  test(
    'invalid update never performs IO and retains the original snapshot',
    () async {
      final repository = _TestRepository()..servers.add(_server(4));
      final container = _container(() async => repository);
      _listen(container);
      final before = await container.read(serversControllerProvider.future);
      final result = await container
          .read(serversControllerProvider.notifier)
          .updateServer(
            4,
            const ServerDraft(
              name: '',
              ip: 'invalid',
              port: '65536',
              user: '',
              authMethod: ServerAuthMethod.ssh,
            ),
          );
      expect(result, isA<ServerSaveValidationFailure>());
      final errors = (result as ServerSaveValidationFailure).errors;
      expect(errors[ServerField.ip], ServerValidationCode.invalidIp);
      expect(
        errors[ServerField.sshPrivateKey],
        ServerValidationCode.sshPrivateKeyRequired,
      );
      expect(errors.clear, throwsUnsupportedError);
      expect(repository.updateCalls, 0);
      expect(
        container.read(serversControllerProvider).asData!.value,
        same(before),
      );
    },
  );

  test('delete removes only the selected metadata after success', () async {
    final repository = _TestRepository()
      ..servers.addAll([_server(8), _server(4)]);
    final container = _container(() async => repository);
    _listen(container);
    final before = await container.read(serversControllerProvider.future);
    final controller = container.read(serversControllerProvider.notifier);
    expect(await controller.deleteServer(4), isA<ServerDeleteSuccess>());
    final after = container.read(serversControllerProvider).asData!.value;
    expect(after.servers.single, same(before.servers.first));
    expect(after.busy, isFalse);
    expect(await controller.deleteServer(8), isA<ServerDeleteSuccess>());
    expect(
      container.read(serversControllerProvider).asData!.value.servers,
      isEmpty,
    );
    expect(repository.deleteCalls, 2);
  });

  test('unknown metadata IDs are not found without repository IO', () async {
    final repository = _TestRepository()..servers.add(_server(4));
    final container = _container(() async => repository);
    _listen(container);
    final before = await container.read(serversControllerProvider.future);
    final controller = container.read(serversControllerProvider.notifier);
    expect(await controller.readServerDraft(99), isA<ServerEditNotFound>());
    expect(
      await controller.updateServer(99, _validDraft),
      isA<ServerSaveNotFound>(),
    );
    expect(await controller.deleteServer(99), isA<ServerDeleteNotFound>());
    expect(
      repository.editCalls + repository.updateCalls + repository.deleteCalls,
      0,
    );
    expect(
      container.read(serversControllerProvider).asData!.value,
      same(before),
    );
  });

  for (final notFound in [false, true]) {
    final error = notFound
        ? const ServerNotFoundException()
        : StateError('fake-secret-sentinel');
    test(
      'read update and delete sanitize errors and retry not-found=$notFound',
      () async {
        final repository = _TestRepository()
          ..servers.add(_server(4))
          ..editError = error
          ..updateError = error
          ..deleteError = error;
        final container = _container(() async => repository);
        _listen(container);
        final before = await container.read(serversControllerProvider.future);
        final controller = container.read(serversControllerProvider.notifier);
        final read = await controller.readServerDraft(4);
        final update = await controller.updateServer(4, _validDraft);
        final delete = await controller.deleteServer(4);
        if (error is ServerNotFoundException) {
          expect(read, isA<ServerEditNotFound>());
          expect(update, isA<ServerSaveNotFound>());
          expect(delete, isA<ServerDeleteNotFound>());
        } else {
          expect(read, isA<ServerEditStorageFailure>());
          expect(update, isA<ServerSaveStorageFailure>());
          expect(delete, isA<ServerDeleteStorageFailure>());
        }
        expect(
          [read, update, delete].toString(),
          isNot(contains('fake-secret-sentinel')),
        );
        final retained = container
            .read(serversControllerProvider)
            .asData!
            .value;
        expect(retained.servers.single, same(before.servers.single));
        expect(retained.busy, isFalse);
        expect(container.read(serversControllerProvider).hasError, isFalse);
        repository
          ..editError = null
          ..updateError = null
          ..deleteError = null;
        expect(await controller.readServerDraft(4), isA<ServerEditSuccess>());
        expect(
          await controller.updateServer(4, _validDraft),
          isA<ServerSaveSuccess>(),
        );
        expect(await controller.deleteServer(4), isA<ServerDeleteSuccess>());
        expect(repository.editCalls, 2);
        expect(repository.updateCalls, 2);
        expect(repository.deleteCalls, 2);
      },
    );
  }

  test(
    'repository update validation remains immutable safe field codes',
    () async {
      final repository = _TestRepository()
        ..servers.add(_server(4))
        ..updateError = const ServerValidationException({
          ServerField.ip: ServerValidationCode.invalidIp,
        });
      final container = _container(() async => repository);
      _listen(container);
      final before = await container.read(serversControllerProvider.future);
      final result = await container
          .read(serversControllerProvider.notifier)
          .updateServer(4, _validDraft);
      expect(result, isA<ServerSaveValidationFailure>());
      expect((result as ServerSaveValidationFailure).errors, {
        ServerField.ip: ServerValidationCode.invalidIp,
      });
      expect(result.errors.clear, throwsUnsupportedError);
      final after = container.read(serversControllerProvider).asData!.value;
      expect(after.servers.single, same(before.servers.single));
      expect(after.busy, isFalse);
    },
  );

  for (final operation in ['read', 'update', 'delete']) {
    test('pending $operation blocks every other operation and retry', () async {
      final gate = Completer<void>();
      final repository = _TestRepository()
        ..servers.add(_server(4))
        ..editGate = gate
        ..updateGate = gate
        ..deleteGate = gate;
      final container = _container(() async => repository);
      _listen(container);
      final before = await container.read(serversControllerProvider.future);
      final controller = container.read(serversControllerProvider.notifier);
      final pending = _runOperation(controller, operation);
      final busy = container.read(serversControllerProvider).asData!.value;
      expect(busy.busy, isTrue);
      expect(busy.loadingDraft, operation == 'read');
      expect(busy.saving, operation == 'update');
      expect(busy.deleting, operation == 'delete');
      expect(busy.servers.single, same(before.servers.single));
      expect(await controller.addServer(_validDraft), isA<ServerSaveIgnored>());
      expect(await controller.readServerDraft(4), isA<ServerEditIgnored>());
      expect(
        await controller.updateServer(4, _validDraft),
        isA<ServerSaveIgnored>(),
      );
      expect(await controller.deleteServer(4), isA<ServerDeleteIgnored>());
      await controller.retry();
      expect(repository.loadCalls, 1);
      expect(repository.saveCalls, 0);
      expect(
        repository.editCalls + repository.updateCalls + repository.deleteCalls,
        1,
      );
      gate.complete();
      await pending;
      expect(
        container.read(serversControllerProvider).asData!.value.busy,
        isFalse,
      );
    });

    for (final fails in [false, true]) {
      test('disposed $operation defers close and ignores its result '
          'failure=$fails', () async {
        final gate = Completer<void>();
        final error = fails ? StateError('fake-secret-sentinel') : null;
        final repository = _TestRepository()
          ..servers.add(_server(4))
          ..editGate = gate
          ..updateGate = gate
          ..deleteGate = gate
          ..editError = error
          ..updateError = error
          ..deleteError = error;
        final container = _container(() async => repository);
        final events = <AsyncValue<ServersState>>[];
        final subscription = _listen(container, events: events);
        await container.read(serversControllerProvider.future);
        final controller = container.read(serversControllerProvider.notifier);
        final pending = _runOperation(controller, operation);
        subscription.close();
        await container.pump();
        final count = events.length;
        expect(repository.closeCalls, 0);
        gate.complete();
        expect(await pending, _ignoredResult(operation));
        await container.pump();
        expect(repository.closeCalls, 1);
        expect(events, hasLength(count));
        expect(
          await _runOperation(controller, operation),
          _ignoredResult(operation),
        );
        expect(
          repository.editCalls +
              repository.updateCalls +
              repository.deleteCalls,
          1,
        );
        expect(events.toString(), isNot(contains('fake-secret-sentinel')));
      });

      test(
        'old $operation cannot change a reopened session failure=$fails',
        () async {
          final gate = Completer<void>();
          final error = fails ? StateError('fake-secret-sentinel') : null;
          final oldRepository = _TestRepository()
            ..servers.add(_server(4))
            ..editGate = gate
            ..updateGate = gate
            ..deleteGate = gate
            ..editError = error
            ..updateError = error
            ..deleteError = error;
          final freshRepository = _TestRepository()..servers.add(_server(9));
          var opens = 0;
          final container = _container(
            () async => ++opens == 1 ? oldRepository : freshRepository,
          );
          final oldSubscription = _listen(container);
          await container.read(serversControllerProvider.future);
          final pending = _runOperation(
            container.read(serversControllerProvider.notifier),
            operation,
          );
          oldSubscription.close();
          await container.pump();
          _listen(container);
          final fresh = await container.read(serversControllerProvider.future);
          expect(fresh.servers.single.id, 9);
          gate.complete();
          expect(await pending, _ignoredResult(operation));
          await container.pump();
          expect(
            container.read(serversControllerProvider).asData!.value,
            same(fresh),
          );
          expect(oldRepository.closeCalls, 1);
          expect(freshRepository.closeCalls, 0);
          expect(opens, 2);
        },
      );
    }
  }

  test(
    'close errors are consumed without leaking into provider state',
    () async {
      final repository = _TestRepository()
        ..closeError = StateError('fake-secret-sentinel');
      final container = _container(() async => repository);
      final subscription = _listen(container);
      await container.read(serversControllerProvider.future);
      subscription.close();
      await container.pump();
      expect(repository.closeCalls, 1);
    },
  );

  for (final operation in ['connectionRead', 'pinRead', 'trust']) {
    for (final failed in [false, true]) {
      test(
        '$operation defers close and rejects stale session failed=$failed',
        () async {
          final repository = _TestRepository()..servers.add(_server(4));
          final gate = Completer<void>();
          switch (operation) {
            case 'connectionRead':
              repository.editGate = gate;
            case 'pinRead':
              repository.pinReadGate = gate;
            case 'trust':
              repository.trustGate = gate;
          }
          final container = _container(() async => repository);
          _listen(container);
          await container.read(serversControllerProvider.future);
          final controller = container.read(serversControllerProvider.notifier);
          final key = ServerHostKey(
            endpoint: ServerEndpoint(ip: '192.0.2.8', port: 443),
            type: 'ssh-ed25519',
            fingerprint: 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
          );
          final Future<Object?> pending = switch (operation) {
            'connectionRead' => controller.readConnectionDraft(_server(4)),
            'pinRead' => controller.readHostKey(_server(4)),
            _ => controller.trustHostKey(_server(4), key),
          };
          final result = pending.then<Object?>(
            (value) => value,
            onError: (Object error, StackTrace stack) => error,
          );
          container.dispose();
          expect(repository.closeCalls, 0);
          if (failed) {
            repository
              ..editError = const ServerStorageException()
              ..pinError = const ServerStorageException();
          }
          gate.complete();
          expect(
            await result,
            anyOf(
              isA<ServerRecordChangedException>(),
              isA<ServerStorageException>(),
            ),
          );
          expect(repository.closeCalls, 1);
        },
      );
    }
  }

  test(
    'connection secrets stay transient and old revision is rejected',
    () async {
      final repository = _TestRepository()..servers.add(_server(4));
      final container = _container(() async => repository);
      _listen(container);
      await container.read(serversControllerProvider.future);
      final controller = container.read(serversControllerProvider.notifier);
      final draft = await controller.readConnectionDraft(_server(4));
      expect(draft.password, _validDraft.password);
      final snapshot = container.read(serversControllerProvider).requireValue;
      expect(snapshot.busy, isFalse);
      expect(snapshot.toString(), isNot(contains(_validDraft.password)));
      await controller.updateServer(4, _validDraft);
      await expectLater(
        controller.readConnectionDraft(_server(4)),
        throwsA(isA<ServerRecordChangedException>()),
      );
    },
  );
}
