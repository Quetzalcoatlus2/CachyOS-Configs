#!/usr/bin/env bash

set -euo pipefail

sink=$(pactl get-default-sink)
sink_info=$(pactl list sinks)
sink_block=$(awk -v sink="$sink" '
  /^Sink #[0-9]+/ {
    if (found) exit
    found = 0
  }
  $1 == "Name:" && $2 == sink { found = 1 }
  found { print }
' <<< "$sink_info")

description=$(awk -F': ' '/^[[:space:]]*Description:/ { print $2; exit }' <<< "$sink_block")
active_port=$(awk -F': ' '/^[[:space:]]*Active Port:/ { print $2; exit }' <<< "$sink_block")
case "${active_port,,} ${description,,}" in
  *headphone*|*headset*|*earphone*|*jabra*|*evolve*) device_icon="🎧" ;;
  *hdmi*) device_icon="📺" ;;
  *phone*) device_icon="📞" ;;
  *portable*) device_icon="📱" ;;
  *car*) device_icon="🚗" ;;
  *speaker*) device_icon="" ;;
  *) device_icon="🔈" ;;
esac

icon_prefix=""
[[ -n "$device_icon" ]] && icon_prefix="${device_icon} "
printf -v tooltip '%sAudio Output Device (PipeWire Sink):\n•Target Device: %s\n•Active Port: %s' \
  "$icon_prefix" "$description" "$active_port"

jq -cn --arg text "$device_icon" --arg tooltip "$tooltip" --arg class "normal" \
  '{text: $text, tooltip: $tooltip, class: $class}'
