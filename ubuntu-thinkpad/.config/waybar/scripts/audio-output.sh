#!/usr/bin/env bash

set -euo pipefail

parent=$PPID
last_payload=""
sub_pid=""

cleanup() {
  if [[ -n "$sub_pid" ]]; then
    kill "$sub_pid" 2>/dev/null || true
    wait "$sub_pid" 2>/dev/null || true
  fi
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

collect() {
  description=""
  active_port=""

  # pactl >= 16 can emit JSON.  Use it when available: one jq pass replaces the
  # two awk passes over the large human-readable sink dump.
  if json_info=$(pactl -f json info 2>/dev/null) && json_sinks=$(pactl -f json list sinks 2>/dev/null); then
    mapfile -t fields < <(
      jq -rn --argjson info "$json_info" --argjson sinks "$json_sinks" '
        $info.default_sink_name as $sink
        | $sinks[]
        | select(.name == $sink)
        | .description, (.active_port // "")
      '
    )
    description=${fields[0]:-}
    active_port=${fields[1]:-}
  fi

  # Older pactl versions (or a transient JSON failure) keep the text path.
  if [[ -z "$description" ]]; then
    sink_name=$(pactl get-default-sink 2>/dev/null || true)
    sink_info=$(pactl list sinks 2>/dev/null || true)
    sink_block=$(awk -v sink="$sink_name" '
      /^Sink #[0-9]+/ {
        if (found) exit
        found = 0
      }
      $1 == "Name:" && $2 == sink { found = 1 }
      found { print }
    ' <<< "$sink_info")

    description=$(awk -F': ' '/^[[:space:]]*Description:/ { print $2; exit }' <<< "$sink_block")
    active_port=$(awk -F': ' '/^[[:space:]]*Active Port:/ { print $2; exit }' <<< "$sink_block")
  fi

  case "${active_port,,} ${description,,}" in
    *headphone*|*headset*|*earphone*|*jabra*|*evolve*) device_icon="🎧" ;;
    *hdmi*) device_icon="📺" ;;
    *phone*) device_icon="📞" ;;
    *portable*) device_icon="📱" ;;
    *car*) device_icon="🚗" ;;
    *) device_icon="" ;;
  esac

  text="$device_icon"
  icon_prefix=""
  [[ -n "$device_icon" ]] && icon_prefix="${device_icon} "
  printf -v tooltip '%sAudio Output Device (PipeWire Sink):\n•Target Device: %s\n•Active Port: %s' \
    "$icon_prefix" "$description" "$active_port"
}

refresh() {
  collect
  local payload
  payload=$(jq -cn --arg text "$text" --arg tooltip "$tooltip" --arg class "normal" \
    '{text: $text, tooltip: $tooltip, class: $class}')
  if [[ "$payload" != "$last_payload" ]]; then
    printf '%s\n' "$payload"
    last_payload="$payload"
  fi
}

refresh

# Continuous emitter: follow PulseAudio/PipeWire sink events instead of
# respawning this script (and pactl/jq) every 5 seconds.  A 30-second refresh
# covers missed events and notices when Waybar has exited; if subscribe is
# unavailable, fall back to the old polling loop.
if command -v pactl >/dev/null 2>&1; then
  coproc SUB { exec pactl subscribe 2>/dev/null; }
  sub_pid=$!
  while true; do
    if IFS= read -r -t 30 -u "${SUB[0]}" event; then
      check_parent || exit 0
      case "$event" in
        *" on server"*|*" on sink #"*|*" on card #"*) refresh ;;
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
  kill "$sub_pid" 2>/dev/null || true
  wait "$sub_pid" 2>/dev/null || true
  sub_pid=""
fi

# Bash self-pipe wait avoids spawning sleep for every fallback refresh.
exec 7<> <(:)
while true; do
  IFS= read -r -t 5 -u 7 _ || true
  check_parent || exit 0
  refresh
done
