#!/usr/bin/env bash
# Waybar notification counter (continuous emitter).
#
# Prints the current notification count as JSON, then follows mako's D-Bus
# activity (new notifications, dismissals, timeouts, restores) instead of
# respawning makoctl and jq every 5 seconds.  A 30-second safety refresh
# covers missed events; if dbus-monitor is unavailable or dies, fall back to
# the old 5-second polling loop.  The emitted JSON matches the previous
# interval-mode command on both hosts.

set -u

parent=$PPID
last_payload=""
mon_pid=""

if [[ -x "$HOME/.local/bin/makoctl" ]]; then
  makoctl="$HOME/.local/bin/makoctl"
else
  makoctl="$(command -v makoctl 2>/dev/null || true)"
fi

stop_monitor() {
  if [[ -n "$mon_pid" ]]; then
    # mon_pid is the coproc subshell when the grep pipeline is active; kill
    # its dbus-monitor/grep children before the subshell so dbus-monitor
    # cannot survive as an orphan while idle.
    command -v pkill >/dev/null 2>&1 && pkill -TERM -P "$mon_pid" 2>/dev/null || true
    kill "$mon_pid" 2>/dev/null || true
    wait "$mon_pid" 2>/dev/null || true
    mon_pid=""
  fi
  command -v pkill >/dev/null 2>&1 && pkill -TERM -P $$ 2>/dev/null || true
}

cleanup() {
  stop_monitor
}
trap cleanup EXIT
trap 'exit 0' INT TERM

check_parent() {
  local stat
  read -r stat < "/proc/$$/stat" 2>/dev/null || return 1
  # shellcheck disable=SC2086 # intentional splitting of /proc/stat fields
  set -- ${stat##*) }
  [ "${2:-}" = "$parent" ]
}

refresh() {
  local raw payload
  raw=""
  if [[ -n "$makoctl" ]]; then
    raw=$("$makoctl" list -j 2>/dev/null || "$makoctl" list 2>/dev/null || true)
  fi
  payload=$(printf '%s' "$raw" | jq -Rsc '
    (try fromjson catch null) as $j
    | (if ($j | type) == "array" then ($j | length)
       elif ($j | type) == "object" then ($j.data[0] | length)
       else ([splits("\n") | select(startswith("Notification "))] | length)
       end) as $n
    | {text: ($n | tostring),
       class: (if $n == 0 then "notif-0" elif $n >= 8 then "notif-8" else "notif-\($n)" end)}
  ' 2>/dev/null) || payload='{"text":"0","class":"notif-0"}'
  if [[ -n "$payload" && "$payload" != "$last_payload" ]]; then
    printf '%s\n' "$payload"
    last_payload="$payload"
  fi
}

refresh

# Follow mako's D-Bus activity (eavesdropping is allowed on the session bus).
# ListNotifications is our own makoctl call and must not retrigger a refresh.
# dbus-monitor prints a multi-line block (header plus string body) per signal;
# compress it to one short interface/member token so bash's read builtin does
# not walk every body line (the same technique as media-idle-inhibit.sh).
if command -v dbus-monitor >/dev/null 2>&1; then
  if command -v grep >/dev/null 2>&1; then
    coproc MON {
      exec dbus-monitor --session \
        "eavesdrop='true',interface='org.freedesktop.Notifications'" \
        "eavesdrop='true',interface='fr.emersion.Mako'" 2>/dev/null \
        | grep --line-buffered -oE 'interface=(org\.freedesktop\.Notifications|fr\.emersion\.Mako); member=[A-Za-z]+'
    }
  else
    coproc MON {
      exec dbus-monitor --session \
        "eavesdrop='true',interface='org.freedesktop.Notifications'" \
        "eavesdrop='true',interface='fr.emersion.Mako'" 2>/dev/null
    }
  fi
  mon_pid=$!
  while true; do
    if IFS= read -r -t 30 -u "${MON[0]}" event; then
      check_parent || exit 0
      case "$event" in
        *"interface=fr.emersion.Mako"*"member=ListNotifications"*) ;;
        *"interface=org.freedesktop.Notifications"*|*"interface=fr.emersion.Mako"*)
          # Coalesce bursts (dismiss -a emits one signal per notification).
          while IFS= read -r -t 0.15 -u "${MON[0]}" _; do :; done
          check_parent || exit 0
          refresh
          ;;
      esac
    else
      rc=$?
      check_parent || exit 0
      if (( rc > 128 )); then
        refresh
      else
        break
      fi
    fi
  done
  stop_monitor
fi

# Bash self-pipe wait avoids spawning sleep for every fallback refresh.
exec 7<> <(:)
while true; do
  IFS= read -r -t 5 -u 7 _ || true
  check_parent || exit 0
  refresh
done
