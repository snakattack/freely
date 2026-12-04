import 'package:freely/features/servers/domain/server_model.dart';

class ServersState {
  new({
    required List<Server> servers,
    this.saving = false,
    this.loadingDraft = false,
    this.deleting = false,
  }) : servers = List.unmodifiable(servers);

  final List<Server> servers;
  final bool saving;
  final bool loadingDraft;
  final bool deleting;

  bool get busy => saving || loadingDraft || deleting;
}

sealed class ServerSaveResult {
  const new();
}

class ServerSaveSuccess extends ServerSaveResult {
  const new(this.server);

  final Server server;
}

class ServerSaveValidationFailure extends ServerSaveResult {
  new(Map<ServerField, ServerValidationCode> errors)
    : errors = Map.unmodifiable(errors);

  final Map<ServerField, ServerValidationCode> errors;
}

class ServerSaveStorageFailure extends ServerSaveResult {
  const new();
}

class ServerSaveIgnored extends ServerSaveResult {
  const new();
}

class ServerSaveNotFound extends ServerSaveResult {
  const new();
}

sealed class ServerEditResult {
  const new();
}

class ServerEditSuccess extends ServerEditResult {
  const new(this.draft);

  final ServerDraft draft;
}

class ServerEditStorageFailure extends ServerEditResult {
  const new();
}

class ServerEditNotFound extends ServerEditResult {
  const new();
}

class ServerEditIgnored extends ServerEditResult {
  const new();
}

sealed class ServerDeleteResult {
  const new();
}

class ServerDeleteSuccess extends ServerDeleteResult {
  const new();
}

class ServerDeleteStorageFailure extends ServerDeleteResult {
  const new();
}

class ServerDeleteNotFound extends ServerDeleteResult {
  const new();
}

class ServerDeleteIgnored extends ServerDeleteResult {
  const new();
}
