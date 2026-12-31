#!/bin/bash
# Root-only ledger items. Run from a terminal: sudo bash ubuntu-thinkpad/apply-root-pending.sh
set -u
[[ $EUID -eq 0 && -n ${SUDO_USER:-} ]] || { echo "Run with sudo from your user account." >&2; exit 1; }
src=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/system
user_home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
failed=()

step() {
    printf '\n== %s ==\n' "$1"
    "$2" || failed+=("$1")
}

save_freeze_log() {
    local dir=$user_home/crash-logs boot=557d7872dcff458699aa196241dcb224
    local out=$dir/freeze-2026-12-22-kernel.log
    local repo_log
    repo_log=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/crash-logs/freeze-2026-12-22-kernel.log
    [[ -s $out ]] && { echo "Already saved: $out"; return 0; }
    install -d -o "$SUDO_USER" -g "$(id -gn "$SUDO_USER")" "$dir" || return 1
    # Prefer the tracked copy: the original journal boot may have rotated out
    # before the deferred root pass runs.
    if [[ -s $repo_log ]]; then
        install -o "$SUDO_USER" -g "$(id -gn "$SUDO_USER")" -m 600 "$repo_log" "$out" || return 1
        echo "Copied tracked freeze log to $out"
        return 0
    fi
    journalctl -k -b "$boot" --no-pager -o short-precise >"$out" || return 1
    chown "$SUDO_USER" "$out" && chmod 600 "$out"
    echo "Saved $(wc -l <"$out") kernel lines to $out"
}

rc6_hold() {
    local unit=i915-rc6-hold.service before after
    local -a files=(/sys/class/drm/card*/gt/gt*/rc6_residency_ms)
    install -o root -g root -m 0644 "$src/etc/systemd/system/$unit" "/etc/systemd/system/$unit" || return 1
    systemctl daemon-reload && systemctl enable "$unit" && systemctl restart "$unit" || return 1
    sleep 2
    if ! systemctl is-active --quiet "$unit"; then
        echo "FAILED: $unit is not active." >&2
        return 1
    fi
    if [[ ! -e ${files[0]} ]]; then
        echo "FAILED: no rc6_residency_ms found; cannot verify the guard." >&2
        return 1
    fi
    before=$(cat "${files[@]}") || { echo "FAILED: cannot read RC6 residency." >&2; return 1; }
    sleep 5
    after=$(cat "${files[@]}") || { echo "FAILED: cannot read RC6 residency." >&2; return 1; }
    if [[ -n $before && $before == "$after" ]]; then
        echo "OK: GPU did not enter RC6 during 5 s (rc6_residency_ms=$after)."
    else
        echo "FAILED: RC6 residency changed or is unreadable ($before -> $after)." >&2
        return 1
    fi
}

battery_helper() {
    local file=usr/local/libexec/battery-suspend-then-hibernate.py
    install -o root -g root -m 0644 "$src/$file" "/$file" && python3 "/$file" --check
}

root_micro() {
    local f
    for f in settings.json bindings.json colorschemes/monokai-black.micro; do
        install -D -o root -g root -m 0644 "$src/root/.config/micro/$f" "/root/.config/micro/$f" || return 1
    done
    echo "Installed."
}

llmnr_off() {
    local file=etc/systemd/resolved.conf.d/llmnr-no.conf
    # No resolved restart: it would disturb the VPN's DNS. Applies at next boot.
    install -D -o root -g root -m 0644 "$src/$file" "/$file" && echo "Installed; active after the next boot."
}

storage_errors() {
    local log
    log=$(journalctl -k -b 0 --no-pager) || return 1
    grep -iE 'i/o error|ext4-fs error|nvme.*(timeout|reset)|hardware error|mce:' <<<"$log" || echo "None since boot."
}

step "Disk and memory errors in this boot's kernel log" storage_errors
step "Save the 2026-12-22 freeze kernel log" save_freeze_log
step "Disable GPU RC6" rc6_hold
step "Battery suspend helper" battery_helper
step "Root Micro config" root_micro
step "LLMNR off" llmnr_off

echo
if ((${#failed[@]})); then
    printf 'FAILED: %s\n' "${failed[@]}"
    exit 1
fi
echo "All root items applied."
