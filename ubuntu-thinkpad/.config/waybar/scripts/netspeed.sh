#!/bin/sh
# Waybar network module: Wi-Fi name, signal, and live throughput in one JSON line per second.
export LC_NUMERIC=C
PATH="$PATH:/usr/sbin:/sbin"

human() { # $1 = bytes, $2 = suffix, $3 = separator before unit (default space)
    # Pure shell arithmetic: avoids four awk forks per second in the loop below.
    sep=${3-' '}
    b=$1
    if [ "$b" -ge 1073741824 ]; then
        whole=$((b / 1073741824))
        hund=$((((b % 1073741824) * 100 + 536870912) / 1073741824))
        if [ "$hund" -eq 100 ]; then whole=$((whole + 1)); hund=0; fi
        printf '%d.%02d%sGB%s' "$whole" "$hund" "$sep" "$2"
    elif [ "$b" -ge 1048576 ]; then
        whole=$((b / 1048576))
        tenth=$((((b % 1048576) * 10 + 524288) / 1048576))
        if [ "$tenth" -eq 10 ]; then whole=$((whole + 1)); tenth=0; fi
        printf '%d.%d%sMB%s' "$whole" "$tenth" "$sep" "$2"
    elif [ "$b" -ge 1024 ]; then
        whole=$((b / 1024))
        tenth=$((((b % 1024) * 10 + 512) / 1024))
        if [ "$tenth" -eq 10 ]; then whole=$((whole + 1)); tenth=0; fi
        printf '%d.%d%sKB%s' "$whole" "$tenth" "$sep" "$2"
    else
        printf '%d%sB%s' "$b" "$sep" "$2"
    fi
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
parent=$PPID
while :; do
    # Stop when the waybar that started us is gone, so reloads don't leave loops behind.
    read -r stat < "/proc/$$/stat"
    # shellcheck disable=SC2086 # intentional splitting of /proc/stat fields
    set -- ${stat##*) }
    [ "$2" = "$parent" ] || exit 0
    iface=$(ip -o route show default 2>/dev/null | awk '{print $5; exit}')
    if [ -n "$iface" ] && [ -r "/sys/class/net/$iface/statistics/rx_bytes" ]; then
        # Wi-Fi name, signal and band refresh every 5 s. One `iw link` call
        # (nl80211) replaces the nmcli scan-list query; nmcli stays as
        # fallback when iw is unavailable or yields no SSID.
        if [ $((tick % 5)) -eq 0 ]; then
            ssid_raw=""
            sig=""
            band=""
            chan=""
            freq=""
            apmac=""
            rxrate=""
            txrate=""
            gw=$(ip route show default 2>/dev/null | awk '{print $3; exit}')
            if command -v iw >/dev/null 2>&1; then
                link=$(iw dev "$iface" link 2>/dev/null)
                ssid_raw=$(printf '%s\n' "$link" | sed -n 's/^\tSSID: //p' | head -n 1)
                sig=$(printf '%s\n' "$link" | awk '/signal:/ {s=int(($2 + 100) * 2); if (s < 0) s = 0; if (s > 100) s = 100; print s; exit}')
                freq=$(printf '%s\n' "$link" | awk '/freq:/ {f = $2; sub(/\..*/, "", f); print f; exit}')
                info=$(iw dev "$iface" info 2>/dev/null)
                chan=$(printf '%s\n' "$info" | awk '/channel/ {print $2; exit}')
                apmac=$(printf '%s\n' "$link" | awk '/^Connected to/ {print $3; exit}')
                rxrate=$(printf '%s\n' "$link" | awk '/rx bitrate:/ {print $3" "$4; exit}')
                txrate=$(printf '%s\n' "$link" | awk '/tx bitrate:/ {print $3" "$4; exit}')
            fi
            if [ -z "$ssid_raw" ]; then
                wifi=$(nmcli -t -f ACTIVE,SSID,SIGNAL dev wifi list --rescan no 2>/dev/null | awk -F: '$1 == "yes" { print $2 "|" $3; exit }')
                ssid_raw=${wifi%|*}
                sig=${wifi##*|}
                freq=""
            fi
            # Escape quotes and backslashes instead of deleting them from the name.
            ssid=$(printf '%s' "$ssid_raw" | sed 's/\\/\\\\/g; s/"/\\"/g')
            if [ -n "$freq" ]; then
                if [ "$freq" -ge 5925 ]; then
                    band="6 GHz"
                elif [ "$freq" -ge 5000 ]; then
                    band="5 GHz"
                elif [ "$freq" -ge 2400 ]; then
                    band="2.4 GHz"
                fi
            fi
        fi
        addr=$(ip -4 -o addr show dev "$iface" 2>/dev/null | awk '{print $4; exit}')
        rx=$(cat "/sys/class/net/$iface/statistics/rx_bytes")
        tx=$(cat "/sys/class/net/$iface/statistics/tx_bytes")
        if [ "$iface" != "$prev_iface" ] || [ "$rx" -lt "$prev_rx" ] || [ "$tx" -lt "$prev_tx" ]; then
            drx=0
            dtx=0
            first=0
        elif [ "$first" = 1 ]; then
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
        down=$(human "$drx" "/s")
        up=$(human "$dtx" "/s")
        dbar=$(human "$drx" "" "")
        ubar=$(human "$dtx" "" "")
        if [ -n "$ssid" ]; then
            net="📶$ssid($sig%)"
        else
            net="🌐${addr:-$iface}"
        fi
        sigtxt=${sig:+$sig%}
        text="$net🔻$dbar🔺$ubar"
        if [ -n "$ssid" ]; then
            net_icon="📶"
        else
            net_icon="🌐"
        fi
        tip="$net_icon Network Connection ($iface):\n•Wi-Fi Name: ${ssid:-none}"
        [ -n "$apmac" ] && tip="$tip\n•Access Point: $apmac"
        [ -n "$band" ] && tip="$tip\n•Band: $band (channel $chan)"
        tip="$tip\n•Signal Quality: ${sigtxt:-n/a}"
        [ -n "$rxrate" ] && tip="$tip\n•Link Rate: $rxrate / $txrate"
        tip="$tip\n•IP Address: ${addr:-none}"
        [ -n "$gw" ] && tip="$tip\n•Gateway: $gw"
        tip="$tip\n•Download: $down\n•Upload: $up\n•Total Received (since boot): $(human "$rx" "")\n•Total Sent (since boot): $(human "$tx" "")\n\nAction: Click to launch nmtui."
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
    sleep 1
done
