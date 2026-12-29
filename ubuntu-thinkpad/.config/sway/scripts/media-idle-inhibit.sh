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

have_pactl=0
command -v pactl >/dev/null 2>&1 && have_pactl=1
have_playerctl=0
command -v playerctl >/dev/null 2>&1 && have_playerctl=1

if [ "$have_pactl" -eq 0 ] && [ "$have_playerctl" -eq 0 ]; then
    echo "media-idle-inhibit: neither pactl nor playerctl found" >&2
    exit 1
fi
if [ "$have_playerctl" -eq 0 ]; then
    echo "media-idle-inhibit: playerctl not found; paused media may block idle" >&2
fi
if [ "$have_pactl" -eq 0 ]; then
    echo "media-idle-inhibit: pactl not found; non-MPRIS audio will not inhibit idle" >&2
fi

if command -v flock >/dev/null 2>&1; then
    lock_dir="${XDG_RUNTIME_DIR:-$HOME/.cache}"
    [ -d "$lock_dir" ] || mkdir -p -- "$lock_dir" || exit 1
    lock="$lock_dir/sway-media-idle-$(id -u).lock"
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
    # Query MPRIS first and in one call: a Playing player is enough to inhibit,
    # even when no sink is RUNNING (muted or silent playback still counts).
    if [ "$have_playerctl" -eq 1 ]; then
        # timeout guards against a stalled D-Bus/PipeWire hanging the poll
        # loop (and the inhibitor state) forever.
        players=$(timeout 3 playerctl -a status --format '{{playerName}} {{status}}' 2>/dev/null) || players=
        while IFS= read -r line; do
            [ -n "$line" ] || continue
            # Read the status from the right: player names normally contain no
            # spaces, but a vendor-prefixed name must not turn into a status.
            player_status=${line##* }
            player=${line% *}
            [ "$player_status" = "Playing" ] && return 0
            [ -n "$player" ] || continue
            player=$(printf '%s' "$player" | tr '[:upper:]' '[:lower:]')
            case "$player" in
                *.instance*) player=${player%%.instance*} ;;
            esac
            mpris_names="$mpris_names $player"
            # Keep the first and last words too, so a sink input named after
            # the process still matches a vendor-prefixed MPRIS name.
            first=${player%% *}
            last=${player##* }
            [ "$first" = "$player" ] || mpris_names="$mpris_names $first"
            [ "$last" = "$player" ] || [ "$last" = "$first" ] || mpris_names="$mpris_names $last"
        done <<EOF
$players
EOF
    fi

    sink_running=1
    if [ "$have_pactl" -eq 1 ]; then
        if sinks=$(LC_ALL=C timeout 3 pactl list sinks 2>/dev/null); then
            printf '%s\n' "$sinks" | grep -q '^[[:space:]]*State: RUNNING$' || sink_running=0
        fi
    fi

    [ "$sink_running" -eq 1 ] || return 1

    if [ "$have_pactl" -eq 1 ]; then
        LC_ALL=C timeout 3 pactl list sink-inputs 2>/dev/null | awk -v names="$mpris_names" '
            function is_mpris(app,   i, n, parts) {
                n = split(names, parts, " ")
                for (i = 1; i <= n; i++)
                    if (parts[i] != "" && (index(app, parts[i]) > 0 || index(parts[i], app) > 0))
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
    sleep 5 9>&-
done
