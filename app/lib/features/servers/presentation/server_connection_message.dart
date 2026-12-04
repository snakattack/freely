import 'package:flutter/widgets.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/features/servers/domain/server_connection_state.dart';

String serverConnectionMessage(
  BuildContext context,
  ServerConnectionError error,
) => switch (error) {
  ServerConnectionError.storage => context.l10n.connectionStorageError,
  ServerConnectionError.recordChanged =>
    context.l10n.connectionRecordChangedError,
  ServerConnectionError.unreachable => context.l10n.connectionUnreachableError,
  ServerConnectionError.timeout => context.l10n.connectionTimeoutError,
  ServerConnectionError.hostKeyMismatch =>
    context.l10n.connectionHostKeyMismatchError,
  ServerConnectionError.authentication =>
    context.l10n.connectionAuthenticationError,
  ServerConnectionError.passphraseRequired => context.l10n.enterPassphrase,
  ServerConnectionError.unsupportedKey =>
    context.l10n.connectionUnsupportedKeyError,
  ServerConnectionError.invalidKey => context.l10n.connectionInvalidKeyError,
  ServerConnectionError.invalidPassphrase =>
    context.l10n.connectionInvalidPassphraseError,
  ServerConnectionError.rebootUnsupported =>
    context.l10n.rebootUnsupportedError,
  ServerConnectionError.invalidSudoPassword =>
    context.l10n.invalidSudoPasswordError,
  ServerConnectionError.rebootRejected => context.l10n.rebootRejectedError,
};
