class XrayRuntimeCommands {
  const new _();

  static const common = r'''
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; export PATH
LC_ALL=C; export LC_ALL
unset BASH_ENV ENV
set -o pipefail
umask 077
[ "$(/usr/bin/uname -s)" = Linux ] || exit 84
[ "$(/usr/bin/id -u)" = 0 ] || exit 74
binary=/usr/local/bin/xray
[ -e "$binary" ] || { printf 'FREELY_MISSING\n'; exit 83; }
standard_unit() {
  file=$1
  expected_exec=$2
  runtime_directory=$3
  [ -f "$file" ] && [ ! -L "$file" ] || return 1
  /usr/bin/awk -v expected="ExecStart=$expected_exec" -v runtime="$runtime_directory" '
    BEGIN {
      modern = "[Unit]\n" \
        "Description=Xray Service\n" \
        "Documentation=https://xtls.github.io/\n" \
        "After=network.target nss-lookup.target\n" \
        "[Service]\n" \
        "User=xray\n" \
        "Group=xray\n" \
        "CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW\n" \
        "AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW\n" \
        "NoNewPrivileges=yes\n" \
        "UMask=0077\n" \
        expected "\n" \
        "Restart=on-failure\n" \
        "RestartPreventExitStatus=23\n" \
        "LimitNPROC=10000\n" \
        "LimitNOFILE=1000000\n" \
        "RuntimeDirectory=" runtime "\n" \
        "RuntimeDirectoryMode=0755\n" \
        "[Install]\n" \
        "WantedBy=multi-user.target\n"
    }
    /^[[:space:]]*($|#)/ { next }
    { content = content $0 "\n" }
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
    END {
      if (content == modern) { print "modern"; exit }
      if (invalid || executions != 1) exit 1
      print "legacy"
    }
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
configured_execution() {
  execution=$(/usr/bin/systemctl show --property=ExecStart --value xray.service) || return 1
  configured='{ path=/usr/local/bin/xray ; argv[]=/usr/local/bin/xray run -config /usr/local/etc/xray/config.json ; ignore_errors=no'
  case "$execution" in "$configured ; start_time="*) ;; *) return 1 ;; esac
  case "${execution#'{ path='}" in *'{ path='*) return 1 ;; esac
  printf '%s\n' "$configured"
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
  service_profile=$(standard_unit /etc/systemd/system/xray.service '/usr/local/bin/xray run -config /usr/local/etc/xray/config.json' xray) || return 1
  template_profile=$(standard_unit /etc/systemd/system/xray@.service '/usr/local/bin/xray run -config /usr/local/etc/xray/%i.json' xray-%i) || return 1
  [ "$service_profile" = "$template_profile" ] || return 1
  standard_dropins /etc/systemd/system/xray.service.d '/usr/local/bin/xray run -config /usr/local/etc/xray/config.json' || return 1
  standard_dropins /etc/systemd/system/xray@.service.d '/usr/local/bin/xray run -config /usr/local/etc/xray/%i.json' || return 1
  fragment=$(/usr/bin/systemctl show --property=FragmentPath --value xray.service) || return 1
  [ "$fragment" = /etc/systemd/system/xray.service ] || return 1
  configured_execution >/dev/null || return 1
  dropins=$(/usr/bin/systemctl show --property=DropInPaths --value xray.service) || return 1
  case "$dropins" in ''|/etc/systemd/system/xray.service.d/10-donot_touch_single_conf.conf) ;; *) return 1 ;; esac
  for property in ExecStartPre ExecStartPost ExecStop ExecStopPost; do
    hooks=$(/usr/bin/systemctl show --property="$property" --value xray.service) || return 1
    [ -z "$hooks" ] || return 1
  done
  instances=$(/usr/bin/systemctl list-units --all --plain --no-legend 'xray@*.service') || return 1
  [ -z "$instances" ] || return 1
}
trusted_path() {
  path=$1
  [ -e "$path" ] && [ ! -L "$path" ] || return 84
  [ "$(/usr/bin/stat -c %u "$path")" = 0 ] || return 74
  mode=$(/usr/bin/stat -c %a "$path") || return 74
  [ "$((8#$mode & 0022))" = 0 ] || return 74
}
layout() {
  for path in / /usr /usr/local /usr/local/bin /usr/local/etc /usr/local/etc/xray /etc /etc/systemd /etc/systemd/system /etc/systemd/system/xray.service /etc/systemd/system/xray@.service "$binary"; do
    trusted_path "$path" || return $?
  done
  for directory in /etc/systemd/system/xray.service.d /etc/systemd/system/xray@.service.d; do
    [ -e "$directory" ] || continue
    trusted_path "$directory" || return $?
    for file in "$directory"/*; do [ -e "$file" ] || continue; trusted_path "$file" || return $?; done
  done
  standard_layout || return 84
  for property in Environment EnvironmentFiles RootDirectory RootImage; do
    value=$(/usr/bin/systemctl show --property="$property" --value xray.service) || return 84
    [ -z "$value" ] || return 84
  done
  user=$(/usr/bin/systemctl show --property=User --value xray.service) || return 84
  service_group=$(/usr/bin/systemctl show --property=Group --value xray.service) || return 84
  case "$service_profile:$user:$service_group" in
    legacy:root:|legacy:nobody:|modern:xray:xray) ;;
    *) return 84 ;;
  esac
  service_gid=$(/usr/bin/id -g "$user") || return 84
  if [ "$service_profile" = modern ]; then
    service_uid=$(/usr/bin/id -u "$user") || return 84
    primary_gid=$service_gid
    service_gid=$(/usr/bin/getent group xray | /usr/bin/awk -F: '
      NR != 1 || $1 != "xray" || NF != 4 || ($4 != "" && $4 != "xray") { invalid=1 }
      { gid=$3 }
      END { if (NR != 1 || invalid) exit 1; print gid }
    ') || return 84
    case "$service_uid:$primary_gid:$service_gid" in *[!0-9:]*|:*|*::*|*:) return 84 ;; esac
    [ "$service_uid" -gt 0 ] && [ "$primary_gid" -gt 0 ] && [ "$service_gid" -gt 0 ] || return 84
    for property in NoNewPrivileges UMask CapabilityBoundingSet AmbientCapabilities; do
      value=$(/usr/bin/systemctl show --property="$property" --value xray.service) || return 84
      case "$property" in
        CapabilityBoundingSet|AmbientCapabilities)
          value=$(printf '%s\n' "$value" | /usr/bin/tr ' ' '\n' | /usr/bin/sort | /usr/bin/paste -sd ' ' -) || return 84 ;;
      esac
      case "$property:$value" in
        NoNewPrivileges:yes|UMask:0077|'CapabilityBoundingSet:cap_net_admin cap_net_bind_service cap_net_raw'|'AmbientCapabilities:cap_net_admin cap_net_bind_service cap_net_raw') ;;
        *) return 84 ;;
      esac
    done
  fi
  for directory in /usr/local/etc /usr/local/etc/xray; do
    [ -d "$directory" ] && [ ! -L "$directory" ] || return 84
    [ "$(/usr/bin/stat -c %u "$directory")" = 0 ] || return 74
    mode=$(/usr/bin/stat -c %a "$directory") || return 74
    [ "$((8#$mode & 0022))" = 0 ] || return 74
  done
  config=/usr/local/etc/xray/config.json
  [ -f "$config" ] && [ ! -L "$config" ] || return 84
  [ -r "$config" ] || return 74
  [ "$(/usr/bin/stat -c %u "$config")" = 0 ] || return 74
  [ "$(/usr/bin/stat -c %h "$config")" = 1 ] || return 84
  mode=$(/usr/bin/stat -c %a "$config") || return 74
  [ "$((8#$mode & 0022))" = 0 ] || return 74
  [ "$(/usr/bin/stat -c %s "$config")" -le 46080 ] || return 87
  if [ "$((8#$mode & 0007))" != 0 ]; then
    [ "$(/usr/bin/tr -d ' \t\r\n' <"$config")" = '{}' ] || return 74
  fi
  if [ "$((8#$mode & 0040))" != 0 ]; then
    group=$(/usr/bin/stat -c %g "$config") || return 74
    [ "$group" = "$service_gid" ] || [ "$user" = root ] || [ "$(/usr/bin/tr -d ' \t\r\n' <"$config")" = '{}' ] || return 74
  fi
  version=$("$binary" version 2>/dev/null | /usr/bin/awk 'NR == 1 && $1 == "Xray" {print $2}') || return 85
  [ "${version#v}" = @VERSION@ ] || return 85
}
identity() {
  effective_execution=$(configured_execution) || return 1
  effective_properties=$(/usr/bin/systemctl show --property=FragmentPath --property=DropInPaths --property=User --property=Group --property=Environment --property=EnvironmentFiles --property=ExecStartPre --property=ExecStartPost --property=ExecStop --property=ExecStopPost --property=CapabilityBoundingSet --property=AmbientCapabilities --property=NoNewPrivileges xray.service) || return 1
  { printf '%s\n%s\n' "$effective_execution" "$effective_properties"
    /usr/bin/sha256sum /etc/systemd/system/xray.service /etc/systemd/system/xray@.service || return 1
    for file in /etc/systemd/system/xray.service.d/* /etc/systemd/system/xray@.service.d/*; do
      [ -f "$file" ] || continue
      /usr/bin/sha256sum "$file" || return 1
    done
  } | /usr/bin/sha256sum | /usr/bin/awk '{print $1}'
}

digest() { /usr/bin/sha256sum "$1" | /usr/bin/awk '{print $1}'; }
active() {
  service_state=$(/usr/bin/systemctl show --property=ActiveState --value xray.service) || return 2
  case "$service_state" in active) return 0 ;; inactive) return 3 ;; *) return 2 ;; esac
}
pid() { /usr/bin/systemctl show --property=MainPID --value xray.service; }
report() {
  layout || return $?
  before=$(digest "$config") || return 86
  service_identity=$(identity) || return 86
  active; active_result=$?
  case "$active_result" in 0) active_state=1 ;; 3) active_state=0 ;; *) return 86 ;; esac
  main_pid=$(pid) || return 86
  printf 'FREELY_RUNTIME\n%s\n%s\n%s\n%s\n' "$before" "$service_identity" "$active_state" "$main_pid"
  /usr/bin/cat "$config" || return 86
  after=$(digest "$config") || return 86
  [ "$before" = "$after" ] || return 88
}
lock() {
  lock_directory=/usr/local/etc/xray/.freely-lock
  if [ ! -e "$lock_directory" ]; then /usr/bin/mkdir -m 700 "$lock_directory" || return 89; fi
  [ -d "$lock_directory" ] && [ ! -L "$lock_directory" ] || return 74
  [ "$(/usr/bin/stat -c %u:%a "$lock_directory")" = 0:700 ] || return 74
  [ ! -L "$lock_directory/lock" ] || return 74
  exec 9>"$lock_directory/lock" || return 74
  /usr/bin/flock -n 9 || return 89
}
read_operation() {
  IFS= read -r operation || return 87
  case "$operation" in ''|*[!A-Za-z0-9-]*) return 87 ;; esac
  [ "${#operation}" -le 80 ] || return 87
  operation_directory=/usr/local/etc/xray/.freely-"$operation"
}
check_operation() {
  [ -d "$operation_directory" ] && [ ! -L "$operation_directory" ] || return 91
  [ "$(/usr/bin/stat -c %u:%a "$operation_directory")" = 0:700 ] || return 74
  for file in state expected candidate-digest service previous-active previous candidate new-pid; do
    [ ! -L "$operation_directory/$file" ] || return 74
    if [ -e "$operation_directory/$file" ]; then
      [ -f "$operation_directory/$file" ] && [ "$(/usr/bin/stat -c %u "$operation_directory/$file")" = 0 ] && [ "$(/usr/bin/stat -c %h "$operation_directory/$file")" = 1 ] || return 74
    fi
  done
}
state() { printf '%s\n' "$1" >"$operation_directory/state.next" && /usr/bin/mv -f -- "$operation_directory/state.next" "$operation_directory/state"; }
recover() {
  check_operation || return 92
  expected_candidate=$(/usr/bin/cat "$operation_directory/candidate-digest") || return 92
  [ "$(digest "$config")" = "$expected_candidate" ] || { state unconfirmed; return 92; }
  [ "$(identity)" = "$(/usr/bin/cat "$operation_directory/service")" ] || { state unconfirmed; return 92; }
  [ -f "$operation_directory/previous" ] || { state unconfirmed; return 92; }
  /usr/bin/cp --preserve=mode,ownership -- "$operation_directory/previous" "$operation_directory/restore" || { state unconfirmed; return 92; }
  /usr/bin/mv -f -- "$operation_directory/restore" "$config" || { state unconfirmed; return 92; }
  if [ "$(/usr/bin/cat "$operation_directory/previous-active")" = 1 ]; then
    /usr/bin/timeout --kill-after=2 20 /usr/bin/systemctl restart xray.service >/dev/null 2>&1 || { state unconfirmed; return 92; }
    active || { state unconfirmed; return 92; }
  else
    /usr/bin/timeout --kill-after=2 20 /usr/bin/systemctl stop xray.service >/dev/null 2>&1 || { state unconfirmed; return 92; }
    active; active_result=$?
    [ "$active_result" = 3 ] || { state unconfirmed; return 92; }
  fi
  [ "$(digest "$config")" = "$(/usr/bin/cat "$operation_directory/expected")" ] || { state unconfirmed; return 92; }
  state recovered || return 92
  /usr/bin/rm -f -- "$operation_directory/previous" "$operation_directory/candidate" "$operation_directory/restore"
  return 0
}

''';

  static const inspect = '''
report

''';

  static const apply = r'''
layout || exit $?
lock || exit $?
read_operation || exit $?
IFS= read -r expected || exit 87
IFS= read -r expected_service || exit 87
IFS= read -r expected_pid || exit 87
IFS= read -r expected_active || exit 87
case "$expected:$expected_service" in *[!0-9a-f:]*|'') exit 87 ;; esac
[ "${#expected}" = 64 ] && [ "${#expected_service}" = 64 ] || exit 87
case "$expected_pid" in ''|*[!0-9]*) exit 87 ;; esac
case "$expected_active" in 0|1) ;; *) exit 87 ;; esac
[ ! -e "$operation_directory" ] && [ ! -L "$operation_directory" ] || exit 91
/usr/bin/mkdir -m 700 "$operation_directory" || exit 74
printf '%s\n' "$expected" >"$operation_directory/expected"
printf '%s\n' "$expected_service" >"$operation_directory/service"
printf '%s\n' "$expected_active" >"$operation_directory/previous-active"
state staged || exit 86
/usr/bin/timeout --kill-after=2 5 /usr/bin/base64 --decode >"$operation_directory/candidate" || exit 87
[ "$(/usr/bin/stat -c %s "$operation_directory/candidate")" -le 46080 ] || exit 87
candidate_digest=$(digest "$operation_directory/candidate") || exit 86
printf '%s\n' "$candidate_digest" >"$operation_directory/candidate-digest"
if ! /usr/bin/timeout --kill-after=2 15 "$binary" run -test -format=json -config "$operation_directory/candidate" >/dev/null 2>&1; then
  state rejected
  /usr/bin/rm -f -- "$operation_directory/candidate"
  exit 90
fi
layout || exit $?
[ "$(digest "$config")" = "$expected" ] && [ "$(identity)" = "$expected_service" ] || { state conflict; /usr/bin/rm -f -- "$operation_directory/candidate"; exit 88; }
active; active_result=$?
case "$active_result" in 0) actual_active=1 ;; 3) actual_active=0 ;; *) state unconfirmed; exit 92 ;; esac
[ "$actual_active" = "$expected_active" ] && [ "$(pid)" = "$expected_pid" ] || { state conflict; /usr/bin/rm -f -- "$operation_directory/candidate"; exit 88; }
/usr/bin/cp --preserve=mode,ownership -- "$config" "$operation_directory/previous" || exit 74
/usr/bin/chown 0:"$service_gid" "$operation_directory/candidate" && /usr/bin/chmod 640 "$operation_directory/candidate" || exit 74
state committing || exit 86
/usr/bin/mv -f -- "$operation_directory/candidate" "$config" || exit 86
state applied || exit 92
if ! /usr/bin/timeout --kill-after=2 20 /usr/bin/systemctl restart xray.service >/dev/null 2>&1; then
  recover && exit 93
  exit 92
fi
healthy=0
for attempt in 1 2 3 4 5; do
  new_pid=$(pid) || new_pid=0
  if active && [ "$new_pid" != 0 ] && [ "$new_pid" != "$expected_pid" ] && [ "$(digest "$config")" = "$candidate_digest" ] && [ "$(identity)" = "$expected_service" ]; then healthy=1; break; fi
  /usr/bin/sleep 1
done
if [ "$healthy" != 1 ]; then recover && exit 93; exit 92; fi
printf '%s\n' "$new_pid" >"$operation_directory/new-pid"
report || { state unconfirmed; exit 92; }

''';

  static const finalize = r'''
layout || exit $?
lock || exit $?
read_operation || exit $?
check_operation || exit $?
IFS= read -r decision || exit 87
case "$decision" in
  recover) recover && exit 93; exit 92 ;;
  confirm)
    [ "$(/usr/bin/cat "$operation_directory/state")" = applied ] || exit 91
    [ "$(digest "$config")" = "$(/usr/bin/cat "$operation_directory/candidate-digest")" ] && [ "$(identity)" = "$(/usr/bin/cat "$operation_directory/service")" ] && active && [ "$(pid)" = "$(/usr/bin/cat "$operation_directory/new-pid")" ] || { state unconfirmed; exit 92; }
    state confirmed || exit 92
    /usr/bin/rm -f -- "$operation_directory/previous" "$operation_directory/candidate"
    report || { state unconfirmed; exit 92; } ;;
  *) exit 87 ;;
esac

''';

  static const receipt = r'''
layout || exit $?
read_operation || exit $?
check_operation || exit $?
receipt_state=$(/usr/bin/cat "$operation_directory/state") || exit 91
case "$receipt_state" in confirmed|applied|recovered|unconfirmed|staged|committing|conflict|rejected) ;; *) exit 91 ;; esac
case "$receipt_state" in
  confirmed|applied)
    [ "$(digest "$config")" = "$(/usr/bin/cat "$operation_directory/candidate-digest")" ] && [ "$(identity)" = "$(/usr/bin/cat "$operation_directory/service")" ] && active && [ "$(pid)" = "$(/usr/bin/cat "$operation_directory/new-pid")" ] || receipt_state=unconfirmed ;;
  recovered)
    [ "$(digest "$config")" = "$(/usr/bin/cat "$operation_directory/expected")" ] || receipt_state=unconfirmed ;;
esac
printf 'FREELY_RECEIPT\n%s\n' "$receipt_state"
report

''';
}
