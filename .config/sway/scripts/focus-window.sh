#!/usr/bin/env bash
# Cycle through visible windows and show the newly focused window's title.
# Sway's focus next/prev does not reliably cross container boundaries, so this
# builds the list itself and wraps around.
set -euo pipefail

direction=${1:-next}
case "$direction" in
    next|prev) ;;
    *) direction=next ;;
esac

# Take one tree snapshot.  The window list, the focused window, and the target
# centre must come from the same state; otherwise a window closing between
# separate get_tree calls can leave the cycle at the wrong index.
tree=$(swaymsg -t get_tree)
visible=$(swaymsg -t get_workspaces | jq -c '[.[] | select(.visible) | .name]')

mapfile -t rows < <(printf '%s\n' "$tree" | jq -r --argjson visible "$visible" '
    (first(.. | objects | select(.type == "con" and .focused == true and .pid != null) | .id) // "") as $focused
    | "FOCUSED\t\($focused)",
      (.. | objects
       | select(.type == "workspace" and (.name as $n | $visible | index($n)))
       | .. | objects
       | select(.type == "con" and .pid != null and .name != null)
       | [(.id | tostring),
          ((.app_id // .window_properties.class // "Window") | gsub("[\\t\\n]"; " ")),
          (.name | gsub("[\\t\\n]"; " ")),
          ((.rect.x + (.rect.width / 2 | floor)) | tostring),
          ((.rect.y + (.rect.height / 2 | floor)) | tostring)]
       | @tsv)
')
[ "${#rows[@]}" -gt 0 ] || exit 0

IFS=$'\t' read -r marker focused <<< "${rows[0]}"
[ "$marker" = FOCUSED ] || exit 0
windows=("${rows[@]:1}")
[ "${#windows[@]}" -gt 0 ] || exit 0

index=-1
for i in "${!windows[@]}"; do
    id=${windows[$i]%%$'\t'*}
    if [ "$id" = "$focused" ]; then
        index=$i
        break
    fi
done

count=${#windows[@]}
if [ "$index" -lt 0 ]; then
    index=0
elif [ "$direction" = next ]; then
    index=$(( (index + 1) % count ))
else
    index=$(( (index - 1 + count) % count ))
fi

target=${windows[$index]%%$'\t'*}
IFS=$'\t' read -r _ app title x y <<< "${windows[$index]}"
swaymsg "[con_id=$target] focus" >/dev/null 2>&1 || true

# Put the pointer on the selected window so hover focus agrees with Alt+Tab
# instead of immediately pulling focus back to the old pointer position.
seat=$(swaymsg -t get_seats | jq -r '.[0].name // empty')
if [ -n "$seat" ] && [ -n "${x:-}" ] && [ -n "${y:-}" ]; then
    swaymsg "seat $seat cursor set $x $y" >/dev/null 2>&1 || true
fi

# Replace the previous OSD instead of stacking one notification per keypress.
state_dir=${XDG_RUNTIME_DIR:-$HOME/.cache}
[ -d "$state_dir" ] || mkdir -p -- "$state_dir"
idfile="$state_dir/sway-focus-osd-${UID}.id"
replaces=()
if [ -s "$idfile" ]; then
    read -r oldid < "$idfile" || true
    [ -n "${oldid:-}" ] && replaces=(-r "$oldid")
fi
if newid=$(notify-send -a "Window focus" -p "${replaces[@]}" "$app" "$title" 2>/dev/null); then
    printf '%s\n' "$newid" > "$idfile"
fi
