#!/bin/sh
# Keep the session awake while audio or MPRIS media is playing.
#
# Holds a logind "idle" inhibitor while an MPRIS player is playing or another
# uncorked audio stream is active. Streams owned by paused MPRIS players are
# ignored: browsers keep their sink RUNNING while a video is paused, and that
# must not block idle. swayidle (built with systemd support) watches logind's
# BlockInhibited property, disables its idle timeouts while the inhibitor is
# held, and re-enables them when playback stops. The inhibitor only covers
# idle, so before-sleep locking still works.

set -u

if ! command -v systemd-inhibit >/dev/null 2>&1; then
    echo "media-idle-inhibit: systemd-inhibit not found" >&2
    exit 1
fi

if ! command -v pactl >/dev/null 2>&1 && ! command -v playerctl >/dev/null 2>&1; then
    echo "media-idle-inhibit: neither pactl nor playerctl found" >&2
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
    mpris_names=

    # A browser can keep its sink RUNNING while a video is paused, so sink
    # state alone is not enough. MPRIS status is authoritative for players
    # that expose it; uncorked streams owned by those players are ignored.
    if command -v pactl >/dev/null 2>&1; then
        if sinks=$(LC_ALL=C pactl list sinks 2>/dev/null); then
            printf '%s\n' "$sinks" | grep -q '^[[:space:]]*State: RUNNING$' || return 1
        fi
    fi

    if command -v playerctl >/dev/null 2>&1; then
        for player in $(playerctl -l 2>/dev/null); do
            status=$(playerctl -p "$player" status 2>/dev/null)
            [ "$status" = "Playing" ] && return 0
            [ -z "$status" ] && continue
            case "$player" in
                *.*) mpris_names="$mpris_names $(printf '%s' "${player%%.*}" | tr '[:upper:]' '[:lower:]')" ;;
                *) mpris_names="$mpris_names $(printf '%s' "$player" | tr '[:upper:]' '[:lower:]')" ;;
            esac
        done
    fi

    if command -v pactl >/dev/null 2>&1; then
        LC_ALL=C pactl list sink-inputs 2>/dev/null | awk -v names="$mpris_names" '
            function is_mpris(app,   i, n, parts) {
                n = split(names, parts, " ")
                for (i = 1; i <= n; i++)
                    if (parts[i] != "" && index(app, parts[i]) > 0)
                        return 1
                return 0
            }
            function flush() {
                if (!started || corked != "no")
                    return
                name = app != "" ? app : binary
                if (name == "" || !is_mpris(name))
                    active = 1
            }
            /^Sink Input #/ {
                flush()
                started = 1
                app = ""
                binary = ""
                corked = ""
                next
            }
            /^[[:space:]]*Corked:/ {
                corked = $2
                next
            }
            /application\.name = / {
                app = tolower($0)
                sub(/^.*application\.name = "/, "", app)
                sub(/".*$/, "", app)
                next
            }
            /application\.process\.binary = / {
                binary = tolower($0)
                sub(/^.*application\.process\.binary = "/, "", binary)
                sub(/".*$/, "", binary)
                next
            }
            END {
                flush()
                exit active ? 0 : 1
            }
        '
        return $?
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
