import 'dart:convert';
import 'dart:typed_data';

import 'package:freely/core/ssh/ssh_command_executor.dart';
import 'package:freely/features/servers/domain/server_sudo_password.dart';
import 'package:freely/features/xray/domain/xray_deployment.dart';

class SshXrayDeployment {
  const new(this.executor);

  final SshCommandExecutor executor;

  static const _findExecutableScript = r'''
find_xray() {
  if [ -e /usr/local/bin/xray ] || [ -L /usr/local/bin/xray ]; then
    printf '%s\n' /usr/local/bin/xray
    return 0
  fi
  if binary=$(command -v xray); then
    printf '%s\n' "$binary"
    return 0
  fi
  search_path=$PATH
  while :; do
    case "$search_path" in
      *:*) directory=${search_path%%:*}; search_path=${search_path#*:}; more=1 ;;
      *) directory=$search_path; more=0 ;;
    esac
    [ -n "$directory" ] || directory=.
    if [ -e "$directory/xray" ] || [ -L "$directory/xray" ]; then
      printf '%s\n' "$directory/xray"
      return 0
    fi
    [ "$more" = 1 ] || return 1
  done
}
''';

  static const discoveryCommand =
      'LC_ALL=C; export LC_ALL\n$_findExecutableScript'
      r'''
binary=$(find_xray) || { printf 'FREELY_XRAY_ABSENT\n'; exit 0; }
[ -f "$binary" ] && [ -x "$binary" ] || exit 73
"$binary" version
''';

  static const _standardLayoutScript = r'''
standard_unit() {
  file=$1
  expected_exec=$2
  [ -f "$file" ] && [ ! -L "$file" ] || return 1
  /usr/bin/awk -v expected="ExecStart=$expected_exec" '
    /^[[:space:]]*($|#)/ { next }
    $0 == expected { executions++; next }
    $0 == "[Unit]" || $0 == "[Service]" || $0 == "[Install]" ||
    $0 == "Description=Xray Service" || $0 == "Documentation=https://github.com/xtls" ||
    $0 == "After=network.target nss-lookup.target" || $0 == "User=nobody" || $0 == "User=root" ||
    $0 == "CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE" ||
    $0 == "AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE" ||
    $0 == "NoNewPrivileges=true" || $0 == "Restart=on-failure" ||
    $0 == "RestartPreventExitStatus=23" || $0 == "LimitNPROC=10000" ||
    $0 == "LimitNOFILE=1000000" || $0 == "RuntimeDirectory=xray" ||
    $0 == "RuntimeDirectory=xray-%i" || $0 == "RuntimeDirectoryMode=0755" ||
    $0 == "WantedBy=multi-user.target" { next }
    { invalid=1 }
    END { if (invalid || executions != 1) exit 1 }
  ' "$file"
}
standard_dropins() {
  directory=$1
  expected_exec=$2
  [ ! -L "$directory" ] || return 1
  [ ! -e "$directory" ] && return 0
  [ -d "$directory" ] || return 1
  for file in "$directory"/* "$directory"/.[!.]* "$directory"/..?*; do
    [ -e "$file" ] || [ -L "$file" ] || continue
    [ "$file" = "$directory/10-donot_touch_single_conf.conf" ] || return 1
    [ -f "$file" ] && [ ! -L "$file" ] || return 1
    /usr/bin/awk -v expected="ExecStart=$expected_exec" '
      /^[[:space:]]*($|#)/ { next }
      $0 == "[Service]" { next }
      $0 == "ExecStart=" { resets++; next }
      $0 == expected { executions++; next }
      { invalid=1 }
      END { if (invalid || resets != 1 || executions != 1) exit 1 }
    ' "$file" || return 1
  done
}
standard_layout() {
  [ "$binary" = /usr/local/bin/xray ] || return 1
  [ -f "$binary" ] && [ -x "$binary" ] && [ ! -L "$binary" ] || return 1
  for directory in /usr /usr/local /usr/local/bin /usr/local/share /etc /etc/systemd /etc/systemd/system; do
    [ -d "$directory" ] && [ ! -L "$directory" ] || return 1
  done
  [ ! -L /usr/local/share/xray ] || return 1
  for directory in /etc/systemd/system /run/systemd/system /usr/lib/systemd/system /lib/systemd/system; do
    for entry in "$directory"/xray@*.service "$directory"/xray@*.service.d "$directory"/*.wants/xray@*.service "$directory"/*.requires/xray@*.service; do
      [ -e "$entry" ] || [ -L "$entry" ] || continue
      case "$entry" in /etc/systemd/system/xray@.service|/etc/systemd/system/xray@.service.d) ;; *) return 1 ;; esac
    done
  done
  [ ! -e /etc/systemd/system/logrotate@.timer ] || return 1
  [ ! -L /etc/systemd/system/logrotate@.timer ] || return 1
  standard_unit /etc/systemd/system/xray.service '/usr/local/bin/xray run -config /usr/local/etc/xray/config.json' || return 1
  standard_unit /etc/systemd/system/xray@.service '/usr/local/bin/xray run -config /usr/local/etc/xray/%i.json' || return 1
  standard_dropins /etc/systemd/system/xray.service.d '/usr/local/bin/xray run -config /usr/local/etc/xray/config.json' || return 1
  standard_dropins /etc/systemd/system/xray@.service.d '/usr/local/bin/xray run -config /usr/local/etc/xray/%i.json' || return 1
  fragment=$(/usr/bin/systemctl show --property=FragmentPath --value xray.service) || return 1
  [ "$fragment" = /etc/systemd/system/xray.service ] || return 1
  execution=$(/usr/bin/systemctl show --property=ExecStart --value xray.service) || return 1
  case "$execution" in '{ path=/usr/local/bin/xray ; argv[]=/usr/local/bin/xray run -config /usr/local/etc/xray/config.json ; ignore_errors=no ;'*) ;; *) return 1 ;; esac
  dropins=$(/usr/bin/systemctl show --property=DropInPaths --value xray.service) || return 1
  case "$dropins" in ''|/etc/systemd/system/xray.service.d/10-donot_touch_single_conf.conf) ;; *) return 1 ;; esac
  for property in ExecStartPre ExecStartPost ExecStop ExecStopPost; do
    hooks=$(/usr/bin/systemctl show --property="$property" --value xray.service) || return 1
    [ -z "$hooks" ] || return 1
  done
  instances=$(/usr/bin/systemctl list-units --all --plain --no-legend 'xray@*.service') || return 1
  [ -z "$instances" ] || return 1
}
''';

  static const _removalDiscoveryCommand =
      'LC_ALL=C; export LC_ALL\n$_findExecutableScript$_standardLayoutScript'
      r'''
binary=$(find_xray) || { printf 'FREELY_XRAY_ABSENT\n'; exit 0; }
standard_layout || exit 84
"$binary" version
''';

  static const _removalScript = r'''
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; export PATH
LC_ALL=C; export LC_ALL
unset BASH_ENV ENV
[ "$(/usr/bin/uname -s)" = Linux ] || exit 74
[ "$(/usr/bin/id -u)" = 0 ] || exit 74
@FREELY_XRAY_DISCOVERY@
@FREELY_XRAY_LAYOUT@
check_removal() {
  binary=$(find_xray) || return 85
  standard_layout || return 84
  output=$("$binary" version) || return 86
  token=$(printf '%s\n' "$output" | /usr/bin/awk 'NR == 1 && $1 == "Xray" { print $2; exit }')
  [ -n "$token" ] || return 86
  [ "${token#v}" = @FREELY_XRAY_EXPECTED@ ] || return 83
}
check_removal || exit $?
temporary=$(/usr/bin/mktemp -d /tmp/freely-xray-remove.XXXXXXXXXX) || exit 80
trap '/usr/bin/rm -rf -- "$temporary"' EXIT
/usr/bin/curl --fail --show-error --silent --location --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 --output "$temporary/install-release.sh" https://github.com/XTLS/Xray-install/raw/main/install-release.sh || exit 80
check_removal || exit $?
DAT_PATH=/usr/local/share/xray
JSON_PATH=/usr/local/etc/xray
JSONS_PATH=''
export DAT_PATH JSON_PATH JSONS_PATH
/bin/bash "$temporary/install-release.sh" remove
status=$?
if [ "$status" != 0 ]; then
  printf 'Freely removal installer exit status: %s\n' "$status" >&2
  exit 81
fi
''';

  static const _installationScript = r'''
LC_ALL=C; export LC_ALL
[ "$(/usr/bin/uname -s)" = Linux ] || exit 74
[ "$(/usr/bin/id -u)" = 0 ] || exit 74
@FREELY_XRAY_DISCOVERY@
present() { find_xray >/dev/null 2>&1; }
present && exit 82
temporary=$(/usr/bin/mktemp -d /tmp/freely-xray.XXXXXXXXXX) || exit 80
trap '/usr/bin/rm -rf -- "$temporary"' EXIT
/usr/bin/curl --fail --show-error --silent --location --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 --output "$temporary/install-release.sh" https://github.com/XTLS/Xray-install/raw/main/install-release.sh || exit 80
present && exit 82
if ! command -v unzip >/dev/null 2>&1 && [ -x /usr/bin/apt ] && [ -x /usr/bin/apt-get ]; then
  /usr/bin/timeout --kill-after=5 60 /usr/bin/apt-get -o APT::Update::Error-Mode=any -o Acquire::Retries=0 update || exit 81
fi
present && exit 82
/bin/bash "$temporary/install-release.sh" install --version @FREELY_XRAY_VERSION@
status=$?
if [ "$status" != 0 ]; then
  printf 'Freely installer exit status: %s\n' "$status" >&2
  exit 81
fi
''';

  static final String installationCommand = _privilegedCommand(password: false);
  static final String passwordInstallationCommand = _privilegedCommand(
    password: true,
  );

  static String _privilegedCommand({required bool password}) {
    final script = _installationScript
        .replaceAll('@FREELY_XRAY_VERSION@', supportedXrayVersion)
        .replaceAll('@FREELY_XRAY_DISCOVERY@', _findExecutableScript)
        .replaceAll("'", r"'\''");
    return _wrapPrivilegedScript(script, password: password);
  }

  static String _wrapPrivilegedScript(
    String script, {
    required bool password,
    bool cleanEnvironment = false,
  }) {
    final shell = cleanEnvironment
        ? '/usr/bin/env -i '
              'PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin '
              'LC_ALL=C DAT_PATH=/usr/local/share/xray '
              'JSON_PATH=/usr/local/etc/xray JSONS_PATH= /bin/bash'
        : '/bin/bash';
    final privilege = password
        ? "/usr/bin/sudo -S -p '' --"
        : '/usr/bin/sudo -n --';
    return '''
LC_ALL=C; export LC_ALL
if [ "\$(/usr/bin/id -u)" = 0 ]; then
  exec $shell -c '$script'
fi
exec $privilege $shell -c '$script'
''';
  }

  Future<String?> inspect() => _discover(null);

  Future<XrayRemovalResult> remove({
    required String expectedVersion,
    String? sudoPassword,
  }) async {
    if (expectedVersion.length > 128 ||
        RegExp(r'^v?[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.-]+)?$')
                .stringMatch(expectedVersion) !=
            expectedVersion) {
      throw const XrayDeploymentException(
        XrayDeploymentError.invalidExpectedVersion,
      );
    }
    if (sudoPassword != null && !ServerSudoPassword.isValid(sudoPassword)) {
      throw const XrayDeploymentException(
        XrayDeploymentError.invalidSudoPassword,
      );
    }
    final expected = expectedVersion.startsWith('v')
        ? expectedVersion
        : 'v$expectedVersion';
    final current = await _execute(
      _removalDiscoveryCommand,
      secret: sudoPassword,
    );
    if (current.exitCode == 84) {
      throw XrayDeploymentException(
        XrayDeploymentError.unsupportedInstallation,
        stderr: _redact(current.stderr, sudoPassword),
      );
    }
    final actual = _discoveredVersion(current, sudoPassword);
    if (actual == null) {
      return const XrayRemovalResult(XrayRemovalStatus.alreadyAbsent);
    }
    if (actual != expected) {
      throw XrayDeploymentException(
        XrayDeploymentError.installationChanged,
        installedVersion: actual,
      );
    }
    final script = _removalScript
        .replaceAll('@FREELY_XRAY_DISCOVERY@', _findExecutableScript)
        .replaceAll('@FREELY_XRAY_LAYOUT@', _standardLayoutScript)
        .replaceAll('@FREELY_XRAY_EXPECTED@', "'${expected.substring(1)}'")
        .replaceAll("'", r"'\''");
    final command = _wrapPrivilegedScript(
      script,
      password: sudoPassword != null,
      cleanEnvironment: true,
    );
    final payload = sudoPassword == null
        ? null
        : Uint8List.fromList(utf8.encode('$sudoPassword\n'));
    SshCommandResult removal;
    try {
      removal = await _execute(
        command,
        secret: sudoPassword,
        timeout: const Duration(minutes: 5),
        stdin: payload,
      );
    } finally {
      payload?.fillRange(0, payload.length, 0);
    }
    if (removal.exitCode == 85) {
      if (await _discover(sudoPassword) == null) {
        return const XrayRemovalResult(XrayRemovalStatus.alreadyAbsent);
      }
      throw const XrayDeploymentException(
        XrayDeploymentError.installationChanged,
      );
    }
    if (removal.exitCode != 0) {
      throw XrayDeploymentException(
        switch (removal.exitCode) {
          80 => XrayDeploymentError.downloadFailed,
          81 => XrayDeploymentError.removalFailed,
          83 => XrayDeploymentError.installationChanged,
          84 => XrayDeploymentError.unsupportedInstallation,
          86 => XrayDeploymentError.unknownInstallation,
          _ => XrayDeploymentError.commandFailed,
        },
        stderr: _redact(removal.stderr, sudoPassword),
        commandSubmitted: true,
      );
    }
    final remaining = await _discoverAfterMutation(sudoPassword);
    if (remaining != null) {
      throw XrayDeploymentException(
        XrayDeploymentError.executableStillAvailable,
        installedVersion: remaining,
        commandSubmitted: true,
      );
    }
    return const XrayRemovalResult(XrayRemovalStatus.removed);
  }

  Future<XrayDeploymentResult> deploy({String? sudoPassword}) async {
    if (sudoPassword != null && !ServerSudoPassword.isValid(sudoPassword)) {
      throw const XrayDeploymentException(
        XrayDeploymentError.invalidSudoPassword,
      );
    }
    final existing = await _discover(sudoPassword);
    if (existing != null) return _existing(existing);
    final payload = sudoPassword == null
        ? null
        : Uint8List.fromList(utf8.encode('$sudoPassword\n'));
    SshCommandResult installation;
    try {
      installation = await _execute(
        sudoPassword == null
            ? installationCommand
            : passwordInstallationCommand,
        secret: sudoPassword,
        timeout: const Duration(minutes: 5),
        stdin: payload,
      );
    } finally {
      payload?.fillRange(0, payload.length, 0);
    }
    if (installation.exitCode == 82) {
      final appeared = await _discover(sudoPassword);
      if (appeared == null) {
        throw const XrayDeploymentException(
          XrayDeploymentError.unknownInstallation,
        );
      }
      return _existing(appeared);
    }
    if (installation.exitCode != 0) {
      throw XrayDeploymentException(
        switch (installation.exitCode) {
          80 => XrayDeploymentError.downloadFailed,
          81 => XrayDeploymentError.installerFailed,
          _ => XrayDeploymentError.commandFailed,
        },
        stderr: _redact(installation.stderr, sudoPassword),
        commandSubmitted: true,
      );
    }
    final actual = await _discoverAfterMutation(
      sudoPassword,
      afterInstall: true,
    );
    if (actual == null) {
      throw const XrayDeploymentException(
        XrayDeploymentError.executableUnavailable,
        commandSubmitted: true,
      );
    }
    if (actual != supportedXrayVersion) {
      throw XrayDeploymentException(
        XrayDeploymentError.installedVersionMismatch,
        installedVersion: actual,
        commandSubmitted: true,
      );
    }
    return XrayDeploymentResult(
      XrayDeploymentStatus.installed,
      installedVersion: actual,
    );
  }

  XrayDeploymentResult _existing(String version) => XrayDeploymentResult(
    version == supportedXrayVersion
        ? XrayDeploymentStatus.alreadyInstalled
        : XrayDeploymentStatus.versionMismatch,
    installedVersion: version,
  );

  Future<String?> _discoverAfterMutation(
    String? secret, {
    bool afterInstall = false,
  }) async {
    try {
      return await _discover(secret, afterInstall: afterInstall);
    } on XrayDeploymentException catch (error) {
      throw XrayDeploymentException(
        error.code,
        stderr: error.stderr,
        installedVersion: error.installedVersion,
        commandSubmitted: true,
      );
    }
  }

  Future<String?> _discover(String? secret, {bool afterInstall = false}) async {
    final result = await _execute(discoveryCommand, secret: secret);
    return _discoveredVersion(result, secret, afterInstall: afterInstall);
  }

  String? _discoveredVersion(
    SshCommandResult result,
    String? secret, {
    bool afterInstall = false,
  }) {
    if (result.exitCode != 0) {
      throw XrayDeploymentException(
        afterInstall && result.exitCode == 73
            ? XrayDeploymentError.executableUnavailable
            : XrayDeploymentError.commandFailed,
        stderr: _redact(result.stderr, secret),
        commandSubmitted: true,
      );
    }
    if (result.stdout == 'FREELY_XRAY_ABSENT\n') return null;
    final version = RegExp(
      r'^Xray (v?[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.-]+)?)(?: |\r?$)',
      multiLine: true,
    ).firstMatch(result.stdout)?.group(1);
    if (version == null) {
      throw XrayDeploymentException(
        XrayDeploymentError.unknownInstallation,
        stderr: _redact(result.stderr, secret),
      );
    }
    return version.startsWith('v') ? version : 'v$version';
  }

  Future<SshCommandResult> _execute(
    String command, {
    required String? secret,
    Duration timeout = const Duration(seconds: 10),
    Uint8List? stdin,
  }) async {
    try {
      return await executor.executeCommand(
        command,
        timeout: timeout,
        stdin: stdin,
      );
    } on SshCommandException catch (error) {
      throw XrayDeploymentException(
        XrayDeploymentError.commandFailed,
        stderr: _redact(error.stderr, secret),
        commandSubmitted: error.submitted,
      );
    } on Object {
      throw const XrayDeploymentException(XrayDeploymentError.commandFailed);
    }
  }

  static String _redact(String value, String? secret) =>
      secret == null || secret.isEmpty
      ? value
      : value.replaceAll(secret, '[redacted]');
}
