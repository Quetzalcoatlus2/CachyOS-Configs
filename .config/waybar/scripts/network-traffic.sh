#!/usr/bin/env bash

NET_RUNTIME="${XDG_RUNTIME_DIR:-$HOME/.cache}"
[ -d "$NET_RUNTIME" ] || mkdir -p -- "$NET_RUNTIME" || exit 1
umask 077
STATE_FILE="$NET_RUNTIME/waybar_net_state-$UID"
META_FILE="$NET_RUNTIME/waybar_net_meta-$UID"

# Set the named variable to the formatted rate. Using printf -v avoids a
# command-substitution subshell for each rate; this runs twice per second.
format_rate() {
    local bps=$2
    if (( bps < 1024 )); then
        printf -v "$1" "%dB" "$bps"
    elif (( bps < 1048576 )); then
        local kb=$(( bps * 10 / 1024 ))
        printf -v "$1" "%d.%dKB" $(( kb / 10 )) $(( kb % 10 ))
    elif (( bps < 1073741824 )); then
        local mb=$(( bps * 10 / 1048576 ))
        printf -v "$1" "%d.%dMB" $(( mb / 10 )) $(( mb % 10 ))
    else
        local gb=$(( bps * 10 / 1073741824 ))
        printf -v "$1" "%d.%dGB" $(( gb / 10 )) $(( gb % 10 ))
    fi
}

# Escape a string for a JSON value without a sed/printf pipeline (the SSID is
# only escaped when metadata refreshes, not every second).
json_escape() {
    local value=$2
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    value=${value//$'\n'/\\n}
    value=${value//$'\r'/\\r}
    value=${value//$'\t'/\\t}
    printf -v "$1" '%s' "$value"
}

# Sleep one second using bash's read timeout on an empty self-pipe instead of
# forking coreutils sleep 60 times a minute. This is a full second of read
# inactivity with no child process and no busy loop.
exec 3<> <(:)
pause_second() {
    read -r -t 1 -u 3 _ || true
}

# Continuous emitter (like calendar-belgium.py and netspeed.sh): Waybar
# reads one JSON line per update. Re-running the whole script every second
# would respawn bash plus coreutils 60 times a minute for the same result.
ssid_raw_cache=
ssid_json_cache=
parent=$PPID
tick=0

# Load persisted metadata once, then keep it in memory. Re-reading the
# NUL-delimited cache file every second accounted for most of the helper's
# CPU, while the stored 15-second timestamp still controls live refreshes.
meta_iface="" meta_time=0 meta_ip="" meta_cidr="" meta_ssid="" meta_chan=""
meta_freq="" meta_band="" meta_rate="" meta_bssid=""
if [[ -f "$META_FILE" ]]; then
    if ! {
        IFS= read -r -d '' meta_iface &&
        IFS= read -r -d '' meta_time &&
        IFS= read -r -d '' meta_ip &&
        IFS= read -r -d '' meta_cidr &&
        IFS= read -r -d '' meta_ssid &&
        IFS= read -r -d '' meta_chan &&
        IFS= read -r -d '' meta_freq &&
        IFS= read -r -d '' meta_band &&
        IFS= read -r -d '' meta_rate &&
        IFS= read -r -d '' meta_bssid
    } 2>/dev/null < "$META_FILE"; then
        meta_iface="" meta_time=0 meta_ip="" meta_cidr="" meta_ssid=""
        meta_chan="" meta_freq="" meta_band="" meta_rate="" meta_bssid=""
    fi
fi

# Route contents change rarely; only re-parse /proc/net/route when the file
# differs from the snapshot (still read every second so failover is immediate).
route_cache=""
route_iface=""
route_gw=""
state_loaded=0
prev_iface="" prev_cs="" prev_rx=0 prev_tx=0
last_iface=""
iface_wireless=0

while true; do
    # Exit when the Waybar that started us is gone, so reloads do not leave
    # loops behind. Reading /proc/$$/stat was ~0.2ms per tick; a builtin
    # kill -0 is cheap, with the exact PPID check every 30 ticks.
    (( ++tick ))
    if (( tick == 1 || tick % 30 == 0 )); then
        read -r stat < "/proc/$$/stat"
        # shellcheck disable=SC2086 # intentional splitting of /proc/stat fields
        set -- ${stat##*) }
        [ "$2" = "$parent" ] || exit 0
    else
        kill -0 "$parent" 2>/dev/null || exit 0
    fi

    IFS= read -r -d '' route_data < /proc/net/route || true
    if [[ "$route_data" != "$route_cache" ]]; then
        route_cache="$route_data"
        route_iface=""
        route_gw=""
        while read -r r_iface r_dest r_gw r_flags _; do
            if [[ "$r_dest" == "00000000" ]] && (( (16#$r_flags & 2) != 0 )); then
                route_iface="$r_iface"
                route_gw="$(( 16#${r_gw:6:2} )).$(( 16#${r_gw:4:2} )).$(( 16#${r_gw:2:2} )).$(( 16#${r_gw:0:2} ))"
                break
            fi
        done <<< "$route_data"
    fi
    iface="$route_iface"
    gw="$route_gw"

    if [[ -z "$iface" ]]; then
        # No default route.  Pick a physical, carrier-up interface instead of the
        # first "up" entry: docker0 and veth* stay up while the laptop is offline
        # and would otherwise report a container address as the connection.
        for devpath in /sys/class/net/*; do
            dev="${devpath##*/}"
            case "$dev" in
                lo|docker*|veth*|br-*|virbr*|tailscale*|zt*|wg*|tun*|tap*) continue ;;
            esac
            [ -d "$devpath/wireless" ] || [ -e "$devpath/device" ] || continue
            read -r state < "$devpath/operstate" 2>/dev/null || continue
            [[ "$state" == "up" ]] || continue
            iface="$dev"
            break
        done
    fi

    if [[ -z "$iface" ]]; then
        printf '{"text":"🚫 Disconnected","tooltip":"🚫 Network Interface Status:\\n•Status: Disconnected","class":"disconnected"}\n'
        pause_second
        continue
    fi

    if [[ "$iface" != "$last_iface" ]]; then
        if [[ -d "/sys/class/net/$iface/wireless" ]]; then
            iface_wireless=1
        else
            iface_wireless=0
        fi
        last_iface="$iface"
    fi
    iface_sys="/sys/class/net/$iface"

    read -r up_str _ < /proc/uptime
    now_cs="${up_str/./}"
    now_sec="${up_str%.*}"

    ip_addr=""
    cidr=""
    ssid="Wi-Fi"
    chan=""
    freq=""
    band=""
    rate=""
    bssid=""
    if [[ "$meta_iface" == "$iface" ]] && (( now_sec - meta_time < 15 )) && [[ -n "$meta_ip" ]]; then
        ip_addr="$meta_ip"
        cidr="$meta_cidr"
        ssid="$meta_ssid"
        chan="$meta_chan"
        freq="$meta_freq"
        band="$meta_band"
        rate="$meta_rate"
        bssid="$meta_bssid"
    fi

    if [[ -z "$ip_addr" ]]; then
        while read -r _ _ _ addr_cidr _; do
            if [[ "$addr_cidr" == */* ]]; then
                ip_addr="${addr_cidr%/*}"
                cidr="${addr_cidr#*/}"
                break
            fi
        done < <(ip -4 -o addr show dev "$iface" 2>/dev/null)

        if (( iface_wireless )); then
            link_info=$(iw dev "$iface" link 2>/dev/null)
            link_ssid=""
            link_freq=""
            if [[ "$link_info" =~ freq:[[:space:]]+([0-9]+) ]]; then
                link_freq="${BASH_REMATCH[1]}"
            fi
            while IFS= read -r line; do
                case "$line" in
                    *"SSID: "*)
                        link_ssid=${line#*SSID: }
                        break
                        ;;
                esac
            done <<< "$link_info"
            if [[ -z "$link_ssid" ]]; then
                nm_wifi=$(nmcli -t -f ACTIVE,SSID dev wifi list --rescan no 2>/dev/null)
                while IFS= read -r line; do
                    case "$line" in
                        yes:*)
                            link_ssid=${line#yes:}
                            # nmcli terse mode escapes ':' and '\'; undo that first.
                            link_ssid=${link_ssid//\\:/:}
                            link_ssid=${link_ssid//\\\\/\\}
                            break
                            ;;
                    esac
                done <<< "$nm_wifi"
            fi
            [[ -n "$link_ssid" ]] && ssid="$link_ssid"
            if [[ -n "$link_freq" ]]; then
                freq="$link_freq"
                if (( freq == 2484 )); then
                    chan=14
                elif (( freq >= 2412 && freq <= 2472 )); then
                    chan=$(( (freq - 2407) / 5 ))
                elif (( freq >= 5000 && freq <= 5895 )); then
                    chan=$(( (freq - 5000) / 5 ))
                elif (( freq >= 5955 && freq <= 7115 )); then
                    chan=$(( (freq - 5950) / 5 ))
                fi
            fi
            if [[ -z "$chan" ]]; then
                wifi_info=$(iw dev "$iface" info 2>/dev/null)
                if [[ "$wifi_info" =~ channel[[:space:]]+([0-9]+)[[:space:]]+\(([0-9]+)[[:space:]]*MHz ]]; then
                    chan="${BASH_REMATCH[1]}"
                    freq="${BASH_REMATCH[2]}"
                fi
            fi
            if [[ -n "$freq" ]]; then
                if (( freq >= 5925 )); then
                    band="6 GHz"
                elif (( freq >= 5000 )); then
                    band="5 GHz"
                elif (( freq >= 2400 )); then
                    band="2.4 GHz"
                fi
            fi
            if [[ "$link_info" =~ rx[[:space:]]bitrate:[[:space:]]+([^[:space:]]+[[:space:]]+[^[:space:]]+) ]]; then
                rate="${BASH_REMATCH[1]}"
            fi
            if [[ "$link_info" =~ Connected[[:space:]]to[[:space:]]+([^[:space:]]+) ]]; then
                bssid="${BASH_REMATCH[1]}"
            fi
        fi
        # Keep the raw value in the metadata cache so quotes, backslashes,
        # pipes and newlines never corrupt cached fields; escape only for JSON.
        meta_iface="$iface"
        meta_time="$now_sec"
        meta_ip="$ip_addr"
        meta_cidr="$cidr"
        meta_ssid="$ssid"
        meta_chan="$chan"
        meta_freq="$freq"
        meta_band="$band"
        meta_rate="$rate"
        meta_bssid="$bssid"
        printf "%s\0" "$iface" "$now_sec" "$ip_addr" "$cidr" "$ssid" "$chan" "$freq" "$band" "$rate" "$bssid" > "$META_FILE"
    fi

    # Escape once when the SSID changes, not once per second.
    if [[ "$ssid" != "$ssid_raw_cache" ]]; then
        json_escape ssid_json_cache "$ssid"
        ssid_raw_cache="$ssid"
    fi
    ssid_json="$ssid_json_cache"

    if [[ -z "$ip_addr" ]]; then
        printf '{"text":"🔗 %s (No IP)","tooltip":"🔗 Network Interface Status:\\n•Device: %s\\n•Status: Connected (No IP)","class":"linked"}\n' "$iface" "$iface"
        pause_second
        continue
    fi

    read -r rx_bytes < "$iface_sys/statistics/rx_bytes"
    read -r tx_bytes < "$iface_sys/statistics/tx_bytes"
    down_rate=0
    up_rate=0

    if (( ! state_loaded )); then
        state_loaded=1
        if [[ -f "$STATE_FILE" ]]; then
            read -r prev_iface prev_cs prev_rx prev_tx < "$STATE_FILE" || true
        fi
    fi
    p_cs="${prev_cs//./}"; dt_cs=$(( now_cs - p_cs ))
    if [[ "$prev_iface" == "$iface" ]] && (( dt_cs > 0 )); then
        (( rx_bytes >= prev_rx )) && down_rate=$(( (rx_bytes - prev_rx) * 100 / dt_cs ))
        (( tx_bytes >= prev_tx )) && up_rate=$(( (tx_bytes - prev_tx) * 100 / dt_cs ))
    fi
    prev_iface="$iface"
    prev_cs="$now_cs"
    prev_rx="$rx_bytes"
    prev_tx="$tx_bytes"
    printf "%s %s %s %s\n" "$iface" "$now_cs" "$rx_bytes" "$tx_bytes" > "$STATE_FILE"

    down_str=""
    up_str=""
    format_rate down_str "$down_rate"
    format_rate up_str "$up_rate"

    if (( iface_wireless )); then
        signal=0
        level=""
        while read -r w_iface _ w_link w_level _; do
            if [[ "${w_iface%:}" == "$iface" ]]; then
                link_int="${w_link%.*}"
                level="${w_level%.*}"
                # Prefer the dBm level; link quality is driver-specific. -50 dBm is
                # treated as full scale and -100 dBm as zero.
                if [[ "$level" =~ ^-?[0-9]+$ ]] && (( level < 0 )); then
                    signal=$(( (level + 100) * 2 ))
                else
                    signal=$(( link_int * 100 / 70 ))
                fi
                (( signal < 0 )) && signal=0
                (( signal > 100 )) && signal=100
                break
            fi
        done < /proc/net/wireless
        text="📶${ssid_json}(${signal}%)🔻${down_str}🔺${up_str}"
        net_icon="📶"
    else
        text="🌐${ip_addr}/${cidr}🔻${down_str}🔺${up_str}"
        net_icon="🌐"
    fi

    tooltip="${net_icon} Network Interface Status:\\n•Device: ${iface}"
    if (( iface_wireless )); then
        tooltip+="\\n•Connection: ${ssid_json}"
        [[ -n "$bssid" ]] && tooltip+="\\n•Access Point: ${bssid}"
        [[ -n "$band" ]] && tooltip+="\\n•Band: ${band} (channel ${chan}, ${freq} MHz)"
        [[ -n "$level" ]] && tooltip+="\\n•Signal: ${level} dBm (${signal}%)"
        [[ -n "$rate" ]] && tooltip+="\\n•Link Rate: ${rate}"
    else
        speed=""
        [[ -r "$iface_sys/speed" ]] && read -r speed < "$iface_sys/speed"
        if [[ "$speed" =~ ^[0-9]+$ ]] && (( speed > 0 )); then
            tooltip+="\\n•Link Speed: ${speed} Mbit/s"
        fi
    fi
    tooltip+="\\n•IP Address: ${ip_addr}/${cidr}"
    [[ -n "$gw" ]] && tooltip="${tooltip}\\n•Gateway: ${gw}"
    tooltip="${tooltip}\\n•Download: ${down_str}\\n•Upload: ${up_str}"

    printf '{"text":"%s","tooltip":"%s","class":"network-traffic"}\n' "$text" "$tooltip"
    pause_second
done
