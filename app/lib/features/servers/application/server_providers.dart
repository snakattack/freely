import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/core/storage/storage_providers.dart';
import 'package:freely/features/servers/data/server_sqlite_repository.dart';
import 'package:freely/features/servers/domain/server_connection_transport.dart';
import 'package:freely/features/servers/domain/server_repository.dart';

final Provider<ServerRepositoryFactory> serverRepositoryFactoryProvider =
    Provider.autoDispose<ServerRepositoryFactory>((ref) {
      final session = ref.watch(encryptedDatabaseSessionProvider.future);
      return () async => EncryptedServerRepository.fromSession(await session);
    });

final serverConnectionTransportFactoryProvider =
    Provider<ServerConnectionTransportFactory>(
      (ref) => throw StateError('SSH transport factory is not configured'),
    );
