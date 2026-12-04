import 'dart:convert';

abstract final class ServerSudoPassword {
  static const maxBytes = 4096;

  static bool isValid(String password) =>
      password.length <= maxBytes &&
      !RegExp(r'[\r\n\x00]').hasMatch(password) &&
      utf8.encode(password).length <= maxBytes;
}
