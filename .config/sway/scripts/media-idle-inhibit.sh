#!/usr/bin/env bash
# Keep the session awake while audio or MPRIS media is playing.
#
# Holds a logind "idle" inhibitor while an MPRIS player is playing or another
# uncorked audio stream is active. Streams owned by paused MPRIS players are
# ignored: browsers keep their sink RUNNING while a video is paused, and that
# must not block idle. swayidle (built with systemd support) watches logind's
# BlockInhibited property, disables its idle timeouts while the inhibitor is
# held, and re-enables them when playback stops. The inhibitor only covers
# idle, so before-sleep locking still works.
#
# Detection is event-driven: dbus-monitor follows MPRIS playback/name-owner
# changes and pactl subscribe follows PipeWire/PulseAudio sink and stream
# state. The D-Bus stream is compressed to one token per signal (bash reads a
# FIFO one byte per syscall). A 60-second safety refresh covers missed
# events, with a 5-second polling fallback if a watcher is unavailable or dies.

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

runtime_dir=${XDG_RUNTIME_DIR:-$HOME/.cache}
[ -d "$runtime_dir" ] || mkdir -p -- "$runtime_dir" || exit 1

if command -v flock >/dev/null 2>&1; then
    lock="$runtime_dir/sway-media-idle-$(id -u).lock"
    exec 9>"$lock"
    flock -n 9 || exit 0
fi

event_dir=
dbus_pid=
pactl_pid=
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
    local p
    for p in "$dbus_pid" "$pactl_pid"; do
        [ -n "$p" ] || continue
        kill "$p" 2>/dev/null || true
        wait "$p" 2>/dev/null || true
    done
    # dbus_pid is only the consumer end of the dbus-monitor pipeline; sweep
    # the remaining direct children (the monitor side) so nothing outlives a
    # restart or session teardown.
    command -v pkill >/dev/null 2>&1 && pkill -TERM -P $$ 2>/dev/null
    exec 3>&- 2>/dev/null || true
    [ -n "$event_dir" ] && rm -rf -- "$event_dir"
}
trap cleanup EXIT
trap 'exit 0' INT TERM HUP

playing() {
    mpris_names=

    # A browser can keep its sink RUNNING while a video is paused, so sink
    # state alone is not enough. MPRIS status is authoritative for players
    # that expose it; uncorked streams owned by those players are ignored.
    # Query MPRIS first and in one call: a Playing player is enough to inhibit,
    # even when no sink is RUNNING (muted or silent playback still counts).
    if [ "$have_playerctl" -eq 1 ]; then
        # timeout guards against a stalled D-Bus/PipeWire hanging the check
        # (and the inhibitor state) forever.
        players=$(timeout 3 playerctl -a status --format '{{playerName}} {{status}}' 2>/dev/null) || players=
        while IFS= read -r line; do
            [ -n "$line" ] || continue
            # Read the status from the right: player names normally contain no
            # spaces, but a vendor-prefixed name must not turn into a status.
            player_status=${line##* }
            player=${line% *}
            [ "$player_status" = "Playing" ] && return 0
            [ -n "$player" ] || continue
            player=${player,,}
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

refresh_state() {
    if playing; then
        if [ -z "$inhibitor_pid" ] || ! kill -0 "$inhibitor_pid" 2>/dev/null; then
            inhibitor_pid=
            systemd-inhibit --what=idle --who=sway-media-idle \
                --why='Audio or video playback is active' --mode=block \
                sleep infinity 9>&- 3>&- &
            inhibitor_pid=$!
        fi
    else
        release
    fi
}

# Keep one read/write end of the FIFO so reads block for events instead of
# spinning on EOF when a watcher exits.
event_dir=$(mktemp -d "$runtime_dir/sway-media-idle.XXXXXX") || exit 1
event_fifo="$event_dir/events"
if ! mkfifo "$event_fifo"; then
    rm -rf -- "$event_dir"
    exit 1
fi
if ! exec 3<>"$event_fifo"; then
    rm -rf -- "$event_dir"
    exit 1
fi

if [ "$have_playerctl" -eq 1 ] && command -v dbus-monitor >/dev/null 2>&1; then
    dbus_rules=(
        "type='signal',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged',path='/org/mpris/MediaPlayer2',arg0='org.mpris.MediaPlayer2.Player'"
        "type='signal',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0namespace='org.mpris.MediaPlayer2'"
    )
    # dbus-monitor prints a multi-line block (~150-300 bytes) per signal, and
    # bash reads the FIFO one byte per syscall; a chatty player (Chromium
    # emits bursts of MPRIS property changes and playerctld re-emits each
    # one) then cost this helper ~2% of a core during playback. Compress the
    # stream to one token per matching signal; the loop below matches on the
    # member names, so nothing is lost. dbus_pid is the consumer end of the
    # pipeline, which exits when dbus-monitor does.
    if command -v grep >/dev/null 2>&1; then
        dbus-monitor --session "${dbus_rules[@]}" 2>/dev/null 3>&- 9>&- \
            | grep --line-buffered -oE 'member=(PropertiesChanged|NameOwnerChanged)' \
            >"$event_fifo" 2>/dev/null 3>&- 9>&- &
    else
        dbus-monitor --session "${dbus_rules[@]}" \
            >"$event_fifo" 2>/dev/null 3>&- 9>&- &
    fi
    dbus_pid=$!
fi
if [ "$have_pactl" -eq 1 ]; then
    pactl subscribe >"$event_fifo" 2>/dev/null 3>&- 9>&- &
    pactl_pid=$!
fi

# With both watchers running, events arrive directly; the periodic check is
# only a safety net. If a watcher is missing or failed at startup, keep the
# old 5-second poll so playback changes are never delayed by a minute.
safety_interval=60
if [[ ( $have_playerctl -eq 1 && -z $dbus_pid ) || ( $have_pactl -eq 1 && -z $pactl_pid ) ]]; then
    safety_interval=5
fi

refresh_state

if [ -n "$dbus_pid" ] && ! kill -0 "$dbus_pid" 2>/dev/null; then
    dbus_pid=
    safety_interval=5
fi
if [ -n "$pactl_pid" ] && ! kill -0 "$pactl_pid" 2>/dev/null; then
    pactl_pid=
    safety_interval=5
fi

while :; do
    if IFS= read -r -t "$safety_interval" -u 3 event; then
        case "$event" in
            *"path=/org/mpris/MediaPlayer2"*|*"member=PropertiesChanged"*|*"member=NameOwnerChanged"*|*" on sink #"*|*" on sink-input #"*|*" on server"*|*" on card #"*)
                # Coalesce a burst (for example one signal plus its argument
                # lines, or sink-input new/change/sink events) into one check.
                while IFS= read -r -t 0.05 -u 3 _; do
                    :
                done
                refresh_state
                ;;
        esac
    else
        rc=$?
        if (( rc > 128 )); then
            if [ -n "$dbus_pid" ] && ! kill -0 "$dbus_pid" 2>/dev/null; then
                dbus_pid=
                safety_interval=5
            fi
            if [ -n "$pactl_pid" ] && ! kill -0 "$pactl_pid" 2>/dev/null; then
                pactl_pid=
                safety_interval=5
            fi
            refresh_state
        else
            break
        fi
    fi
done
