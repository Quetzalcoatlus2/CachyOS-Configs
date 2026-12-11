#!/usr/bin/env bash
# Simulate upgrades using the local APT indexes; never require root here.
set -u
export LC_ALL=C
rc=0
output=$(apt-get -s --with-new-pkgs upgrade 2>&1) || rc=$?
# Unreadable root-only source lists leave the count incomplete: keep the normal
# display (like the CachyOS widget) and explain the gap in the tooltip.
unreadable_re='^W: Unable to read /etc/apt/sources\.list(\.d/[^ ]*)? - open \(13: Permission denied\)$'
partial=$(printf '%s\n' "$output" | grep -E "$unreadable_re")
if (( rc == 0 )) && printf '%s\n' "$output" | grep -vE "$unreadable_re" | grep -qE '^[WE]:'; then
    rc=1
fi
if (( rc != 0 )); then
    python3 - "$rc" "$output" <<'PY'
import html
import json
import sys
print(json.dumps({
    "text": "📦?",
    "class": "error",
    "tooltip": html.escape(f"📦 APT update check failed (exit {sys.argv[1]}):\n{sys.argv[2]}"),
}))
PY
    exit 0
fi
n=$(printf '%s\n' "$output" | awk '/^Inst / {n++} END {print n+0}')
tip="📦 System Package Synchronization:
•Available Updates: $n packages pending
•Frequency: Checked hourly using local APT indexes
•Last checked: $(date '+%Y-%m-%d %H:%M')
•Last checked: $(date '+%Y-%m-%d %H:%M')

Action: Click to refresh indexes, review and install Ubuntu updates.
Private source builds, Snap and Flatpak are not updated by this widget."
if [[ -n $partial ]]; then
    tip="$tip

Partial count: some APT sources are readable by root only:
$partial
Click to run the full sudo update."
fi
if (( n == 0 )); then
    class=updated
elif (( n <= 10 )); then
    class=low
elif (( n <= 35 )); then
    class=medium
else
    class=high
fi
# State-change notification, mirroring the CachyOS widget: remember the
# comparable package set and notify only when it changes. Untrusted runs
# (simulation failure or partial sources) never touch the state.
state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/waybar-updates"
state_file="$state_dir/packages"
state_ok=1
(( rc == 0 )) || state_ok=0
[[ -z $partial ]] || state_ok=0
if (( state_ok )) && mkdir -p "$state_dir" 2>/dev/null; then
    new_state=$(printf '%s\n' "$output" | grep '^Inst ' | sort || true)
    if [[ ! -f $state_file ]]; then
        # First run: remember the baseline without notifying.
        printf '%s' "$new_state" > "$state_file" 2>/dev/null || true
    elif ! cmp -s <(printf '%s' "$new_state") "$state_file" 2>/dev/null; then
        old_total=$(grep -c '^Inst ' "$state_file" 2>/dev/null || true)
        if (( n > 0 )); then
            if (( old_total == 0 )); then
                title="APT updates available: $n"
            else
                title="APT updates changed: $n"
            fi
            security_count=$(printf '%s\n' "$output" | grep -c -- '-security' || true)
            body="Security updates: $security_count"
            preview=$(printf '%s\n' "$output" | awk '/^Inst / {print $2}' | head -n 15 | sed 's/^/• /')
            [[ -n $preview ]] && body+=$'\n\n'"$preview"
            command -v notify-send >/dev/null 2>&1 && notify-send -a "System Updates" -i system-software-update "$title" "$body" 2>/dev/null || true
        elif (( old_total > 0 )); then
            command -v notify-send >/dev/null 2>&1 && notify-send -a "System Updates" -i system-software-update \
                "System is up to date" "No APT updates remain." 2>/dev/null || true
        fi
        printf '%s' "$new_state" > "$state_file" 2>/dev/null || true
    fi
fi

python3 - "$n" "$class" "$tip" <<'PY'
import html
import json
import sys
print(json.dumps({"text": f"📦{sys.argv[1]}", "class": sys.argv[2], "tooltip": html.escape(sys.argv[3])}))
PY
