#!/bin/sh
# Keep the session awake while audio or MPRIS media is playing.
#
# Holds a logind "idle" inhibitor while a sink is running or an MPRIS player is
# playing. swayidle (built with systemd support) watches logind's BlockInhibited
# property, disables its idle timeouts while the inhibitor is held, and
# re-enables them when playback stops. The inhibitor only covers idle, so
# before-sleep locking still works.

set -u

if ! command -v systemd-inhibit >/dev/null 2>&1; then
    echo "media-idle-inhibit: systemd-inhibit not found" >&2
    exit 1
fi

if command -v flock >/dev/null 2>&1; then
    lock="${XDG_RUNTIME_DIR:-/tmp}/sway-media-idle.lock"
    exec 9>"$lock"
    flock -n 9 || exit 0
fi

inhibitor_pid=

release() {
    if [ -n "$inhibitor_pid" ]; then
        kill "$inhibitor_pid" 2>/dev/null || true
        wait "$inhibitor_pid" 2>/dev/null || true
        inhibitor_pid=
    fi
}

cleanup() {
    release
}
trap cleanup EXIT
trap 'exit 0' INT TERM

playing() {
    if command -v pactl >/dev/null 2>&1; then
        if pactl list sinks 2>/dev/null | grep -q '^[[:space:]]*State: RUNNING$'; then
            return 0
        fi
    fi
    if command -v playerctl >/dev/null 2>&1; then
        if playerctl -a status 2>/dev/null | grep -qx 'Playing'; then
            return 0
        fi
    fi
    return 1
}

while :; do
    if playing; then
        if [ -z "$inhibitor_pid" ] || ! kill -0 "$inhibitor_pid" 2>/dev/null; then
            inhibitor_pid=
            systemd-inhibit --what=idle --who=sway-media-idle \
                --why='Audio or video playback is active' --mode=block \
                sleep infinity 9>&- &
            inhibitor_pid=$!
        fi
    else
        release
    fi
    sleep 2 9>&-
done
