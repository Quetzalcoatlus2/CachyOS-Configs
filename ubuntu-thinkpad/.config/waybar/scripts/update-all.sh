#!/usr/bin/env bash
# Ubuntu counterpart of the CachyOS update-all.sh flow, using APT-native
# equivalents for each phase (paru/pacman have no Ubuntu meaning):
#   counts -> refresh -> upgrade -> autoremove review -> cache report ->
#   .dpkg-* conffile leftovers -> deleted-library diagnostic ->
#   kernel/reboot check -> summary.
# Designed to mirror the CachyOS script's safety properties: inspections are
# read-only simulations, removals are prompted, nothing is restarted or
# rebooted automatically, and failures surface in the summary.
set -u

dry_run=0
case "${1:-}" in
    --dry-run|-n) dry_run=1 ;;
    --help|-h)
        printf 'Usage: update-all.sh [--dry-run]\nUpdates Ubuntu APT packages only; dry-run uses existing indexes without sudo.\n'
        exit 0 ;;
    '') ;;
    *) printf 'Unknown argument: %s\n' "$1" >&2; exit 2 ;;
esac
if (( $# > 1 )); then
    printf 'Too many arguments\n' >&2
    exit 2
fi

WORKDIR=""
INIT_TOTAL=0
INIT_SECURITY=0
FINAL_TOTAL=0
FINAL_SECURITY=0
UPGRADE_STATUS="not started"
AUTOREMOVE_STATUS="not run"
CACHE_STATUS="not run"
CONFFILE_STATUS="not run"
SERVICE_STATUS="not run"
REBOOT_STATUS="unknown"

section() { printf '\n== %s ==\n' "$*"; }
info() { printf '%s\n' "$*"; }
ok() { printf 'OK: %s\n' "$*"; }
warn() { printf 'WARN: %s\n' "$*" >&2; }

finish() {
    local rc=$?
    trap - EXIT
    [[ -n $WORKDIR ]] && rm -rf -- "$WORKDIR"
    if (( ! dry_run )); then
        local pid
        while read -r pid; do
            kill -s RTMIN+8 "$pid" || printf 'Could not refresh Waybar PID %s\n' "$pid" >&2
        done < <(pgrep -u "$(id -u)" -x waybar)
    fi
    if (( rc != 0 )); then
        printf '\nUpdate workflow failed (exit %s). Review the errors above.\n' "$rc" >&2
    fi
    if [[ -t 0 && ${UPDATE_ALL_NO_PAUSE:-0} != 1 ]]; then
        printf '\nPress any key to close...'
        read -r -s -n 1
    fi
    exit "$rc"
}
trap finish EXIT

WORKDIR=$(mktemp -d "${TMPDIR:-/tmp}/ubuntu-update-all.XXXXXX") || exit 1

ask_yes_no() {
    # Non-interactive stdin (tests, pipes) always answers No.
    [[ -t 0 ]] || return 1
    local prompt=$1 answer
    printf '%s [y/N] ' "$prompt"
    read -r answer || answer=""
    case $answer in
        y|Y|yes|YES) return 0 ;;
        *) return 1 ;;
    esac
}

# Simulation-based counts, mirroring collect_counts() on CachyOS. Sets
# C_TOTAL/C_SECURITY from `apt-get -s upgrade` output in $WORKDIR/sim.out.
collect_counts() {
    local out=$1
    C_TOTAL=0
    C_SECURITY=0
    if apt-get -s --with-new-pkgs upgrade >"$out" 2>/dev/null; then
        C_TOTAL=$(grep -c '^Inst ' "$out" || true)
        C_SECURITY=$(grep -c -- '-security' "$out" || true)
    else
        warn "APT simulation unavailable (apt-get -s upgrade failed); counts shown as 0."
    fi
}

print_counts() {
    printf '  %-24s %s\n' "APT updates" "$C_TOTAL"
    printf '  %-24s %s\n' "Security updates" "$C_SECURITY"
}

review_autoremove() {
    section "Autoremovable packages"
    local sim pkgs
    sim=$(apt-get -s autoremove 2>/dev/null || true)
    pkgs=$(printf '%s\n' "$sim" | awk '
        /^The following packages will be REMOVED:/ {cut=1; next}
        cut && NF == 0 {exit}
        cut && $0 !~ /^(0 upgraded|[0-9]+ upgraded)/ {print}
    ')
    if [[ -z $pkgs ]]; then
        ok "No autoremovable packages."
        AUTOREMOVE_STATUS="none"
        return
    fi
    local count
    count=$(printf '%s\n' "$pkgs" | wc -w)
    printf 'Autoremovable packages (%s):\n' "$count"
    printf '%s\n' "$pkgs" | sed 's/^/  /'
    if (( dry_run )); then
        info "[dry-run] Would offer to remove these with: sudo apt-get autoremove"
        AUTOREMOVE_STATUS="dry-run ($count listed)"
        return
    fi
    if ! ask_yes_no "Remove these autoremovable packages with apt-get autoremove?"; then
        info "Autoremove skipped."
        AUTOREMOVE_STATUS="skipped ($count pending)"
        return
    fi
    if sudo apt-get autoremove; then
        ok "Autoremove finished."
        AUTOREMOVE_STATUS="removed $count"
    else
        warn "Autoremove failed."
        AUTOREMOVE_STATUS="removal failed"
    fi
}

review_cache() {
    section "Package cache"
    local size
    size=$(du -sh /var/cache/apt/archives 2>/dev/null | awk '{print $1}')
    if [[ -n $size ]]; then
        info "APT archive cache: $size (/var/cache/apt/archives)"
    else
        info "APT archive cache: not present"
    fi
    info "Old versions are pruned by the apt-daily autoclean timer; use 'sudo apt-get clean' explicitly only if you want the whole cache emptied."
    if (( dry_run )); then
        CACHE_STATUS="dry-run"
    else
        CACHE_STATUS="reported only (autoclean timer manages)"
    fi
}

review_conffiles() {
    section "Config file leftovers (.dpkg-*)"
    local -a leftovers=()
    while IFS= read -r f; do
        leftovers+=("$f")
    done < <(find /etc -maxdepth 4 \( -name '*.dpkg-old' -o -name '*.dpkg-new' -o -name '*.dpkg-dist' \) 2>/dev/null)
    if (( ${#leftovers[@]} == 0 )); then
        ok "No .dpkg-* leftovers in /etc."
        CONFFILE_STATUS="none"
        return
    fi
    printf 'Leftover dpkg conffile versions (%d):\n' "${#leftovers[@]}"
    printf '  %s\n' "${leftovers[@]}"
    if (( dry_run )); then
        CONFFILE_STATUS="dry-run (${#leftovers[@]} listed)"
        return
    fi
    CONFFILE_STATUS="${#leftovers[@]} leftover(s) listed"
    if ask_yes_no "Show diffs against the current configuration files?"; then
        local f base
        for f in "${leftovers[@]}"; do
            base=$(printf '%s' "$f" | sed 's/\.dpkg-[a-z]*$//')
            printf '\n--- %s vs %s ---\n' "$base" "$f"
            diff -u "$base" "$f" 2>/dev/null | head -n 60 || true
        done
    fi
}

service_diagnostic() {
    section "Service restart diagnostic"
    local failed_count=0
    if command -v systemctl >/dev/null 2>&1; then
        failed_count=$(systemctl --failed --no-legend --plain 2>/dev/null | grep -c . || true)
    fi
    if (( failed_count )); then
        warn "Failed system units: $failed_count (see: systemctl --failed)"
    fi
    if (( dry_run )); then
        info "[dry-run] Would list processes using deleted libraries."
        SERVICE_STATUS="dry-run ($failed_count failed unit(s))"
        return
    fi
    if ! command -v lsof >/dev/null 2>&1; then
        warn "lsof is missing; deleted-library detection is unavailable."
        SERVICE_STATUS="lsof missing"
        return
    fi
    local deleted_pids
    deleted_pids=$(lsof +L1 -nP -Fpn 2>/dev/null | awk '/^p[0-9]+/ {pid=substr($0,2)} /^n.*\(deleted\)/ && pid {seen[pid]=1} END {for (p in seen) print p}' | sort -u)
    local count=0
    if [[ -n $deleted_pids ]]; then
        count=$(printf '%s\n' "$deleted_pids" | wc -l)
        warn "$count process(es) use deleted files (updated libraries/binaries):"
        local pid comm
        for pid in $deleted_pids; do
            comm=$(tr -d '\0' <"/proc/$pid/comm" 2>/dev/null || printf 'pid %s' "$pid")
            printf '  %s (pid %s)\n' "$comm" "$pid"
        done
        info "Restart those processes (or reboot) when convenient; nothing was restarted automatically."
    else
        ok "No processes use deleted libraries."
    fi
    SERVICE_STATUS="$count process(es) using deleted files"
    (( failed_count )) && SERVICE_STATUS+=", $failed_count previously failed unit(s)"
}

kernel_check() {
    section "Kernel and reboot check"
    local running newest
    running=$(uname -r)
    newest=$(find /boot -maxdepth 1 -name 'vmlinuz-*' 2>/dev/null | sort -V | tail -n 1 | sed 's/.*vmlinuz-//')
    if [[ -z $newest ]]; then
        warn "No kernel images found in /boot; cannot determine reboot need."
        REBOOT_STATUS="unknown (no /boot images)"
        return
    fi
    if [[ $running == "$newest" ]]; then
        ok "Running kernel $running is the newest installed ($newest)."
    else
        warn "Running kernel $running != newest installed $newest."
        REBOOT_STATUS="recommended"
        return
    fi
    if [[ -f /var/run/reboot-required ]]; then
        warn "System flags a reboot (/var/run/reboot-required)."
        REBOOT_STATUS="recommended"
    else
        REBOOT_STATUS="not required"
        ok "No reboot required."
    fi
}

print_summary() {
    section "Result"
    (( dry_run )) && warn "DRY RUN: no packages, files or services were changed."
    printf '  %-28s %s\n' "Upgrade" "$UPGRADE_STATUS"
    printf '  %-28s %s\n' "Updates at start" "$INIT_TOTAL ($INIT_SECURITY security)"
    printf '  %-28s %s\n' "Updates after" "$FINAL_TOTAL ($FINAL_SECURITY security)"
    printf '  %-28s %s\n' "Autoremove" "$AUTOREMOVE_STATUS"
    printf '  %-28s %s\n' "Package cache" "$CACHE_STATUS"
    printf '  %-28s %s\n' "Config files remaining" "$CONFFILE_STATUS"
    printf '  %-28s %s\n' "Services" "$SERVICE_STATUS"
    printf '  %-28s %s\n' "Reboot" "$REBOOT_STATUS"
}

if [[ ${UPDATE_ALL_NO_BANNER:-0} != 1 ]] && command -v fastfetch >/dev/null 2>&1; then
    fastfetch || printf 'Fastfetch banner failed; continuing with APT.\n' >&2
fi
printf 'Ubuntu package updates\nPrivate builds, Snap and Flatpak are not included.\n'

section "Available updates"
collect_counts "$WORKDIR/initial.out"
INIT_TOTAL=$C_TOTAL
INIT_SECURITY=$C_SECURITY
print_counts
if (( dry_run )); then
    section "Upgrade plan (simulation)"
    cat "$WORKDIR/initial.out"
    info "[dry-run] Would run: sudo apt-get -o APT::Update::Error-Mode=any update && sudo apt-get --with-new-pkgs upgrade"
    UPGRADE_STATUS="skipped (dry-run)"
else
    section "Refresh indexes"
    sudo apt-get -o APT::Update::Error-Mode=any update || exit "$?"
    printf '\nReview the upgrade plan below; APT will ask before installing.\n'
    sudo apt-get --with-new-pkgs upgrade || exit "$?"
    UPGRADE_STATUS="success"
    if [[ -f /var/run/reboot-required ]]; then
        printf '\nA reboot is required; restart manually when convenient.\n'
    fi
fi

review_autoremove
review_cache
review_conffiles
service_diagnostic
kernel_check

section "Post-upgrade update check"
if (( dry_run )); then
    info "[dry-run] Skipping post-upgrade check; initial counts are shown in the summary."
    FINAL_TOTAL=$INIT_TOTAL
    FINAL_SECURITY=$INIT_SECURITY
else
    collect_counts "$WORKDIR/final.out"
    FINAL_TOTAL=$C_TOTAL
    FINAL_SECURITY=$C_SECURITY
    if (( FINAL_TOTAL == 0 )); then
        ok "No APT updates remain."
    else
        warn "Post-upgrade check still reports $FINAL_TOTAL pending update(s)."
    fi
fi

print_summary
