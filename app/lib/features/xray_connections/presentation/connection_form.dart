import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/features/xray_connections/domain/managed_connection.dart';
import 'package:freely/features/xray_connections/protocols/vless_reality/presentation/vless_reality_form.dart';

typedef ConnectionFormBuilder = Widget Function(
  ValueChanged<ConnectionDraft> onChanged, {
  ConnectionDraft? initialDraft,
});

class ConnectionFormRegistration {
  const new({
    required this.builder,
    required this.initialDraft,
    required this.port,
  });
  final ConnectionFormBuilder builder;
  final ConnectionDraft initialDraft;
  final int Function(ConnectionDraft) port;
}

final connectionFormsProvider =
    Provider<Map<String, ConnectionFormRegistration>>(
      (ref) => {'vless-reality': vlessRealityFormRegistration},
    );
