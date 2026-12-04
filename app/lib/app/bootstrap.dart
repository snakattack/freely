import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/app/freely_app.dart';
import 'package:freely/features/servers/application/server_providers.dart';
import 'package:freely/features/servers/data/dart_ssh_server_transport.dart';
import 'package:freely/features/servers/domain/server_connection_transport.dart';
import 'package:freely/features/servers/domain/server_repository.dart';

void runFreelyApp({
  ServerRepositoryFactory? serverRepositoryFactory,
  ServerConnectionTransportFactory? serverConnectionTransportFactory,
}) {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    ProviderScope(
      overrides: [
        if (serverRepositoryFactory != null)
          serverRepositoryFactoryProvider.overrideWithValue(
            serverRepositoryFactory,
          ),
        serverConnectionTransportFactoryProvider.overrideWithValue(
          serverConnectionTransportFactory ?? DartSshServerTransport.new,
        ),
      ],
      child: const FreelyApp(),
    ),
  );
}
