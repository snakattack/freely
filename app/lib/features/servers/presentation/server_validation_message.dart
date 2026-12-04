import 'package:flutter/widgets.dart';
import 'package:freely/core/localization/localization.dart';
import 'package:freely/features/servers/domain/server_model.dart';

String? serverValidationMessage(
  BuildContext context,
  ServerValidationCode? code,
) => switch (code) {
  ServerValidationCode.nameRequired => context.l10n.validationNameRequired,
  ServerValidationCode.invalidIp => context.l10n.validationInvalidIp,
  ServerValidationCode.invalidPort => context.l10n.validationInvalidPort,
  ServerValidationCode.userRequired => context.l10n.validationUserRequired,
  ServerValidationCode.passwordRequired =>
    context.l10n.validationPasswordRequired,
  ServerValidationCode.sshPrivateKeyRequired =>
    context.l10n.validationSshPrivateKeyRequired,
  null => null,
};
