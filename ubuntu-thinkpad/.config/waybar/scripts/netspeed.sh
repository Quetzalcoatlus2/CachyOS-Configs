#!/usr/bin/env bash
# Waybar network module: Wi-Fi name, signal, and live throughput in one JSON line per second.
export LC_NUMERIC=C
PATH="$PATH:/usr/sbin:/sbin"

have_iw=0
command -v iw >/dev/null 2>&1 && have_iw=1

human() { # $1 = variable, $2 = bytes, $3 = suffix, $4 = separator before unit (default space)
    # Sets the named variable with pure shell arithmetic: avoids four
    # command-substitution subshells per second in the loop below.
    local out=$1 bytes=$2 suffix=$3 sep
    if (( $# >= 4 )); then
        sep=$4
    else
        sep=' '
    fi
    if (( bytes >= 1073741824 )); then
        local whole=$(( bytes / 1073741824 ))
        local hund=$(( ((bytes % 1073741824) * 100 + 536870912) / 1073741824 ))
        if (( hund == 100 )); then whole=$(( whole + 1 )); hund=0; fi
        printf -v "$out" '%d.%02d%sGB%s' "$whole" "$hund" "$sep" "$suffix"
    elif (( bytes >= 1048576 )); then
        local whole=$(( bytes / 1048576 ))
        local tenth=$(( ((bytes % 1048576) * 10 + 524288) / 1048576 ))
        if (( tenth == 10 )); then whole=$(( whole + 1 )); tenth=0; fi
        printf -v "$out" '%d.%d%sMB%s' "$whole" "$tenth" "$sep" "$suffix"
    elif (( bytes >= 1024 )); then
        local whole=$(( bytes / 1024 ))
        local tenth=$(( ((bytes % 1024) * 10 + 512) / 1024 ))
        if (( tenth == 10 )); then whole=$(( whole + 1 )); tenth=0; fi
        printf -v "$out" '%d.%d%sKB%s' "$whole" "$tenth" "$sep" "$suffix"
    else
        printf -v "$out" '%d%sB%s' "$bytes" "$sep" "$suffix"
    fi
}

# Sleep one second through bash's read timeout on an empty self-pipe instead
# of forking coreutils sleep (and four human() command substitutions) every
# second. This is a full second of read inactivity with no child process.
exec 3<> <(:)
pause_second() {
    read -r -t 1 -u 3 _ || true
}

prev_rx=0
prev_tx=0
prev_iface=""
first=1
tick=0
ssid=""
sig=""
band=""
chan=""
addr=""
down=""
up=""
dbar=""
ubar=""
total_rx=""
total_tx=""
parent=$PPID
while :; do
    # Stop when the waybar that started us is gone, so reloads don't leave loops behind.
    read -r stat < "/proc/$$/stat"
    # shellcheck disable=SC2086 # intentional splitting of /proc/stat fields
    set -- ${stat##*) }
    [ "$2" = "$parent" ] || exit 0
    # Parse the default route from /proc/net/route in pure shell (no per-second
    # ip/awk forks). Gateway is little-endian hex; convert to dotted quad.
    iface=""
    gw=""
    while read -r r_iface r_dest r_gw r_flags _; do
        if [[ "$r_dest" == "00000000" ]] && (( (16#$r_flags & 2) != 0 )); then
            iface=$r_iface
            if [[ "$r_gw" != "00000000" ]]; then
                r_num=$((0x$r_gw))
                gw="$((r_num & 255)).$(((r_num >> 8) & 255)).$(((r_num >> 16) & 255)).$(((r_num >> 24) & 255))"
            fi
            break
        fi
    done < /proc/net/route
    if [[ -n "$iface" && -r "/sys/class/net/$iface/statistics/rx_bytes" ]]; then
        # Wi-Fi name, signal and band refresh every 5 s. One `iw link` call
        # (nl80211) replaces the nmcli scan-list query; nmcli stays as
        # fallback when iw is unavailable or yields no SSID.
        if [[ "$iface" != "$prev_iface" ]] || (( tick % 5 == 0 )); then
            ssid_raw=""
            sig=""
            band=""
            chan=""
            freq=""
            apmac=""
            rxrate=""
            txrate=""
            if [[ -d "/sys/class/net/$iface/wireless" ]]; then
                if (( have_iw )); then
                    link=$(iw dev "$iface" link 2>/dev/null)
                    # shellcheck disable=SC2086 # intentional whitespace splitting of iw fields
                    while IFS= read -r line; do
                        case $line in
                            *"SSID: "*)
                                [[ -n "$ssid_raw" ]] || ssid_raw=${line#*SSID: } ;;
                            *"signal:"*)
                                set -- ${line#*signal:}; sig=$1 ;;
                            *"freq:"*)
                                set -- ${line#*freq:}; freq=${1%%.*} ;;
                            "Connected to "*)
                                apmac=${line#Connected to }; apmac=${apmac%% *} ;;
                            *"rx bitrate:"*)
                                set -- ${line#*rx bitrate:}; rxrate="$1 $2" ;;
                            *"tx bitrate:"*)
                                set -- ${line#*tx bitrate:}; txrate="$1 $2" ;;
                        esac
                    done <<EOF
$link
EOF
                    if [[ -n "$sig" ]]; then
                        sig=${sig%%.*}
                        sig=$(( (sig + 100) * 2 ))
                        if (( sig < 0 )); then sig=0; elif (( sig > 100 )); then sig=100; fi
                    fi
                fi
                if [[ -z "$ssid_raw" ]]; then
                    wifi=$(nmcli -t -f ACTIVE,SSID,SIGNAL dev wifi list --rescan no 2>/dev/null)
                    while IFS= read -r line; do
                        case $line in
                            yes:*)
                                rest=${line#yes:}
                                w_sig=${rest##*:}
                                w_ssid=${rest%:*}
                                # nmcli terse mode escapes ':' and '\'; undo that first.
                                ssid_raw=$w_ssid
                                ssid_raw=${ssid_raw//\\:/:}
                                ssid_raw=${ssid_raw//\\\\/\\}
                                sig=$w_sig
                                break
                                ;;
                        esac
                    done <<EOF
$wifi
EOF
                    freq=""
                fi
            fi
            # Escape JSON-significant characters instead of deleting them.
            ssid=$ssid_raw
            ssid=${ssid//\\/\\\\}
            ssid=${ssid//\"/\\\"}
            ssid=${ssid//$'\t'/\\t}
            ssid=${ssid//$'\r'/\\r}
            ssid=${ssid//$'\n'/\\n}
            if [[ -n "$freq" ]] && [[ "$freq" =~ ^[0-9]+$ ]]; then
                if (( freq >= 5925 )); then
                    band="6 GHz"
                elif (( freq >= 5000 )); then
                    band="5 GHz"
                elif (( freq >= 2400 )); then
                    band="2.4 GHz"
                fi
                # iw link already provides the frequency; derive the channel
                # there instead of calling `iw dev ... info` every 5 seconds.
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
            # Only fall back to the extra query when `iw link` had no usable
            # frequency (older drivers or unusual output).
            if [[ -z "$chan" ]] && (( have_iw )); then
                info=$(iw dev "$iface" info 2>/dev/null)
                # shellcheck disable=SC2086 # intentional whitespace splitting of iw fields
                while IFS= read -r line; do
                    case $line in
                        *"channel "*)
                            set -- ${line#*channel}; chan=$1; break ;;
                    esac
                done <<EOF
$info
EOF
            fi
        fi
        # The IPv4 address rarely changes: refresh on interface change and every 30 s.
        if [[ "$iface" != "$prev_iface" ]] || (( tick % 30 == 0 )); then
            addr=""
            while read -r _ _ _ addr_cidr _; do
                if [[ -n "$addr_cidr" ]]; then
                    addr=$addr_cidr
                    break
                fi
            done < <(ip -4 -o addr show dev "$iface" 2>/dev/null)
        fi
        read -r rx < "/sys/class/net/$iface/statistics/rx_bytes"
        read -r tx < "/sys/class/net/$iface/statistics/tx_bytes"
        if [[ "$iface" != "$prev_iface" ]] || (( rx < prev_rx )) || (( tx < prev_tx )); then
            drx=0
            dtx=0
            first=0
        elif (( first == 1 )); then
            drx=0
            dtx=0
            first=0
        else
            drx=$((rx - prev_rx))
            dtx=$((tx - prev_tx))
        fi
        prev_rx=$rx
        prev_tx=$tx
        prev_iface=$iface
        human down "$drx" "/s"
        human up "$dtx" "/s"
        human dbar "$drx" "" ""
        human ubar "$dtx" "" ""
        if [[ -n "$ssid" ]]; then
            net="📶$ssid($sig%)"
        else
            net="🌐${addr:-$iface}"
        fi
        sigtxt=${sig:+$sig%}
        text="$net🔻$dbar🔺$ubar"
        if [[ -n "$ssid" ]]; then
            net_icon="📶"
        else
            net_icon="🌐"
        fi
        human total_rx "$rx" ""
        human total_tx "$tx" ""
        tip="$net_icon Network Connection ($iface):\n•Wi-Fi Name: ${ssid:-none}"
        [[ -n "$apmac" ]] && tip="$tip\n•Access Point: $apmac"
        [[ -n "$band" ]] && tip="$tip\n•Band: $band (channel $chan)"
        tip="$tip\n•Signal Quality: ${sigtxt:-n/a}"
        [[ -n "$rxrate" ]] && tip="$tip\n•Link Rate: $rxrate / $txrate"
        tip="$tip\n•IP Address: ${addr:-none}"
        [[ -n "$gw" ]] && tip="$tip\n•Gateway: $gw"
        tip="$tip\n•Download: $down\n•Upload: $up\n•Total Received (since boot): $total_rx\n•Total Sent (since boot): $total_tx\n\nAction: Click to launch nmtui."
    else
        ssid=""
        sig=""
        band=""
        chan=""
        prev_iface=""
        text="🚫 offline"
        tip="🚫 No default network route.\n\nAction: Click to launch nmtui."
    fi
    printf '{"text": "%s", "tooltip": "%s"}\n' "$text" "$tip"
    tick=$((tick + 1))
    pause_second
done
