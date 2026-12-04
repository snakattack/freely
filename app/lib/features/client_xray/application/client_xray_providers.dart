import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/features/client_xray/data/windows_client_xray_runtime.dart';
import 'package:freely/features/client_xray/data/xray_client_config.dart';
import 'package:freely/features/connections/domain/client_connection_runtime.dart';

final clientConnectionConfigBuilderProvider =
    Provider<ClientConnectionConfigBuilder>((ref) => XrayClientConfigBuilder());

final clientConnectionRuntimeProvider = Provider<ClientConnectionRuntime>(
  (ref) => WindowsClientXrayRuntime(),
);
