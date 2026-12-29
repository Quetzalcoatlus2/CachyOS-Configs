#!/bin/sh
# Notify once per charge cycle when every system battery reaches 100%.
# Only BAT* supplies are considered; a wireless mouse/keyboard battery must not
# suppress or trigger the laptop's notification.
# Skipped while docked to the DisplayLink (evdi) monitor, which keeps the
# laptop charging all the time and would otherwise nag all day.

POWER_SUPPLY_DIR=${POWER_SUPPLY_DIR:-/sys/class/power_supply}
RUNDIR=${XDG_RUNTIME_DIR:-$HOME/.cache}
[ -d "$RUNDIR" ] || mkdir -p -- "$RUNDIR" || exit 1
STATE="$RUNDIR/battery-full-notified"

# Single instance: sway exec runs again on every reload.
exec 9>"$RUNDIR/battery-full-notify.lock"
flock -n 9 || exit 0

docked() {
    for s in /sys/class/drm/card*-*/status; do
        c=${s%/status}
        [ "$(cat "$s" 2>/dev/null)" = connected ] || continue
        case $(readlink -f "$c/device/driver" 2>/dev/null) in
            *evdi*) return 0 ;;
        esac
    done
    return 1
}

batteries_full() {
    found=0
    battery_count=0
    full=1
    for bat in "$POWER_SUPPLY_DIR"/BAT*; do
        [ -r "$bat/status" ] || continue
        [ -r "$bat/capacity" ] || continue
        present=$(cat "$bat/present" 2>/dev/null || echo 1)
        [ "$present" = 0 ] && continue
        status=$(cat "$bat/status" 2>/dev/null) || return 1
        capacity=$(cat "$bat/capacity" 2>/dev/null) || return 1
        case "$capacity" in
            ''|*[!0-9]*) return 1 ;;
        esac
        found=1
        battery_count=$((battery_count + 1))
        case "$status" in
            Full) ;;
            Charging) [ "$capacity" -ge 100 ] || full=0 ;;
            "Not charging") [ "$capacity" -ge 100 ] || full=0 ;;
            *) full=0 ;;
        esac
    done
    [ "$found" -eq 1 ] && [ "$full" -eq 1 ]
}

while :; do
    if batteries_full; then
        if [ ! -e "$STATE" ] && ! docked; then
            : > "$STATE"
            if [ "$battery_count" -gt 1 ]; then
                notify-send -a batsignal -t 15000 -i battery-full-charged \
                    "Batteries full" "All batteries are fully charged"
            else
                notify-send -a batsignal -t 15000 -i battery-full-charged \
                    "Battery full" "Battery is fully charged"
            fi
        fi
    else
        rm -f "$STATE"
    fi
    sleep 60
done
