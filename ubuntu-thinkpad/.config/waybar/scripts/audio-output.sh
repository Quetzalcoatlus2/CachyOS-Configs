#!/usr/bin/env bash

set -euo pipefail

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
  *speaker*) device_icon="" ;;
  *) device_icon="🔈" ;;
esac

text="$device_icon"
icon_prefix=""
[[ -n "$device_icon" ]] && icon_prefix="${device_icon} "
printf -v tooltip '%sAudio Output Device (PipeWire Sink):\n•Target Device: %s\n•Active Port: %s' \
  "$icon_prefix" "$description" "$active_port"

jq -cn --arg text "$text" --arg tooltip "$tooltip" --arg class "normal" \
  '{text: $text, tooltip: $tooltip, class: $class}'
