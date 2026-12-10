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
SIM_OUT=""
ERRORS=()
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
    local out=$1 rc message
    SIM_OUT=$out
    C_TOTAL=0
    C_SECURITY=0
    if apt-get -s --with-new-pkgs upgrade >"$out" 2>"$out.err"; then
        C_TOTAL=$(grep -c '^Inst ' "$out" || true)
        C_SECURITY=$(grep -c -- '-security' "$out" || true)
    else
        rc=$?
        message=$(head -n 1 "$out.err" 2>/dev/null)
        warn "APT simulation unavailable (exit $rc)${message:+: $message}; counts shown as 0."
        ERRORS+=("APT simulation failed (exit $rc)${message:+: $message}")
    fi
}

print_counts() {
    printf '  %-24s %s\n' "APT updates" "$C_TOTAL"
    printf '  %-24s %s\n' "Security updates" "$C_SECURITY"
    if (( C_SECURITY > 0 )) && [[ -n $SIM_OUT && -f $SIM_OUT ]]; then
        printf 'Security updates in plan:\n'
        awk '/^Inst / && /-security/ {printf "  %s\n", $2}' "$SIM_OUT" | head -n 20
    fi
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

show_diff() {
    local old=$1 new=$2
    if cmp -s -- "$old" "$new"; then
        info "Files are identical."
        return 0
    fi
    diff -u -- "$old" "$new" 2>/dev/null | head -n 60 || true
}

view_path() {
    local path=$1
    if command -v less >/dev/null 2>&1 && [[ -t 1 ]]; then
        less -R -- "$path"
    else
        sed -n '1,240p' -- "$path"
    fi
}

edit_path() {
    local path=$1 micro_path
    micro_path=$(command -v micro 2>/dev/null || true)
    if [[ -n $micro_path ]]; then
        if ! sudo "$micro_path" -- "$path"; then
            warn "Editor exited with an error; $path was not changed by this workflow."
        fi
    elif ! sudo -e -- "$path"; then
        warn "Editor exited with an error; $path was not changed by this workflow."
    fi
}

# Pending new conffile version (.dpkg-new): mirror of the CachyOS .pacnew
# review — diff first, then replace (with timestamped backup) / edit /
# view / keep-and-delete / skip / quit.
review_one_dpkg_new() {
    local file=$1
    local base=${file%.dpkg-new}
    local action backup

    printf '\n%s\n' "$file"
    if [[ -L $base ]]; then
        warn "$base is a symlink; replacing it could break the link target. Prefer edit/merge."
    fi
    if [[ -f $base ]]; then
        show_diff "$base" "$file"
    else
        warn "Current file $base does not exist."
    fi

    while :; do
        printf 'Action [r]eplace current / [e]dit current / [v]iew new / [k]eep current+remove new / [s]kip / [q]uit: '
        read -r action || { printf '\n'; return; }
        action=${action:0:1}
        printf '\n'
        case $action in
            r|R)
                if [[ -L $base ]]; then
                    warn "Refusing automatic replacement of a symlink; edit or merge manually."
                    continue
                fi
                if [[ -e $base && ! -f $base ]]; then
                    warn "Refusing to replace $base because it is not a regular file."
                    continue
                fi
                if [[ -e $base ]]; then
                    ask_yes_no "Replace $base with $file? A timestamped backup will be kept." || {
                        info "Replacement cancelled."
                        continue
                    }
                else
                    ask_yes_no "Create $base from $file?" || {
                        info "Creation cancelled."
                        continue
                    }
                fi
                backup=""
                if [[ -e $base ]]; then
                    backup="$base.pacorig.$(date +%Y%m%d-%H%M%S)"
                    if ! sudo cp -a -- "$base" "$backup"; then
                        warn "Could not create backup $backup; $file was left in place."
                        continue
                    fi
                fi
                if sudo cp -- "$file" "$base" && sudo rm -f -- "$file"; then
                    if [[ -n $backup ]]; then
                        ok "Replaced $base (backup: $backup)."
                    else
                        ok "Created $base from $file."
                    fi
                else
                    warn "Replacement failed; $file was left in place."
                fi
                return
                ;;
            e|E)
                if [[ -f $base ]]; then
                    edit_path "$base"
                else
                    warn "Current file does not exist; use [v]iew or restore from $file."
                fi
                ;;
            v|V)
                view_path "$file"
                ;;
            k|K)
                if ! ask_yes_no "Keep $base and delete $file? This discards the packaged version."; then
                    info "Kept $file."
                    continue
                fi
                if sudo rm -f -- "$file"; then
                    ok "Removed $file; kept $base."
                else
                    warn "Could not remove $file."
                fi
                return
                ;;
            s|S)
                info "Skipped $file."
                return
                ;;
            q|Q)
                REVIEW_QUIT=1
                return
                ;;
            *)
                warn "Unknown action."
                ;;
        esac
    done
}

# Saved previous conffile version (.dpkg-old): mirror of the .pacsave flow,
# minus restore (the current file always exists here; reverting is manual).
review_one_dpkg_old() {
    local file=$1
    local base=${file%.dpkg-old}
    local action

    printf '\n%s\n' "$file"
    if [[ -f $base ]]; then
        show_diff "$base" "$file"
    else
        warn "No current $base exists; this is a saved configuration from a removed package."
    fi

    while :; do
        printf 'Action [e]dit save / [v]iew save / [d]elete save / [s]kip / [q]uit: '
        read -r action || { printf '\n'; return; }
        action=${action:0:1}
        printf '\n'
        case $action in
            e|E)
                edit_path "$file"
                ;;
            v|V)
                view_path "$file"
                ;;
            d|D)
                if ! ask_yes_no "Delete $file permanently?"; then
                    info "Delete cancelled."
                    continue
                fi
                if sudo rm -f -- "$file"; then
                    ok "Deleted $file."
                else
                    warn "Could not delete $file."
                fi
                return
                ;;
            s|S)
                info "Skipped $file."
                return
                ;;
            q|Q)
                REVIEW_QUIT=1
                return
                ;;
            *)
                warn "Unknown action."
                ;;
        esac
    done
}

review_conffiles() {
    section "Config file review"
    local -a leftovers=()
    while IFS= read -r f; do
        leftovers+=("$f")
    done < <(find /etc -xdev -maxdepth 4 \( -name '*.dpkg-old' -o -name '*.dpkg-new' -o -name '*.dpkg-dist' \) -print 2>/dev/null | LC_ALL=C sort)

    CONFFILE_STATUS=${#leftovers[@]}
    if (( ${#leftovers[@]} == 0 )); then
        ok "No .dpkg-* leftover files found."
        return
    fi

    printf 'Pending configuration files (%d):\n' "${#leftovers[@]}"
    printf '  %s\n' "${leftovers[@]}"

    if (( dry_run )); then
        info "[dry-run] Would review each file above interactively."
        CONFFILE_STATUS="dry-run (${#leftovers[@]} pending review)"
        return
    fi

    if [[ ! -t 0 ]]; then
        info "Non-interactive stdin; leftovers listed only."
        CONFFILE_STATUS="${#leftovers[@]} listed (non-interactive)"
        return
    fi

    warn "Review carefully before replacing a file; packaged defaults can drop local settings."
    REVIEW_QUIT=0
    local file base
    for file in "${leftovers[@]}"; do
        [[ -e $file ]] || continue
        case $file in
            *.dpkg-new) review_one_dpkg_new "$file" ;;
            *.dpkg-old) review_one_dpkg_old "$file" ;;
            *.dpkg-dist)
                base=$(printf '%s' "$file" | sed 's/\.dpkg-dist$//')
                printf '\n%s\n' "$file"
                if [[ -f $base ]]; then
                    show_diff "$base" "$file"
                else
                    warn "No current $base exists; this is a packaged default with no live counterpart."
                fi
                ;;
        esac
        (( REVIEW_QUIT )) && break
    done

    leftovers=()
    while IFS= read -r f; do
        leftovers+=("$f")
    done < <(find /etc -xdev -maxdepth 4 \( -name '*.dpkg-old' -o -name '*.dpkg-new' -o -name '*.dpkg-dist' \) -print 2>/dev/null | LC_ALL=C sort)
    CONFFILE_STATUS=${#leftovers[@]}
    if (( ${#leftovers[@]} > 0 )); then
        warn "${#leftovers[@]} configuration file(s) still need review."
    else
        ok "All configuration files reviewed."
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
    local running newest kernel_reboot=0 fwupd_reboot=0
    running=$(uname -r)
    newest=$(find /boot -maxdepth 1 -name 'vmlinuz-*' 2>/dev/null | sort -V | tail -n 1 | sed 's/.*vmlinuz-//')

    if [[ -z $newest ]]; then
        warn "No kernel images found in /boot; cannot determine reboot need from kernel versions."
        kernel_reboot=1
    elif [[ $running == "$newest" ]]; then
        ok "Running kernel $running is the newest installed ($newest)."
    else
        warn "Running kernel $running != newest installed $newest."
        kernel_reboot=1
    fi

    if [[ -f /var/run/reboot-required ]]; then
        warn "System flags a reboot (/var/run/reboot-required)."
        kernel_reboot=1
    fi

    if command -v fwupdmgr >/dev/null 2>&1; then
        if timeout 15 fwupdmgr get-devices 2>/dev/null | grep -q 'Needs reboot'; then
            fwupd_reboot=1
            warn "fwupd reports a device with 'Update State: Needs reboot'."
        fi
    fi

    if (( kernel_reboot || fwupd_reboot )); then
        REBOOT_STATUS="recommended"
        warn "Reboot recommended after finishing. No reboot was performed automatically."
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
    if (( ${#ERRORS[@]} > 0 )); then
        printf '\n'
        local message
        for message in "${ERRORS[@]}"; do
            warn "$message"
        done
    fi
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
    # Authenticate once up front (like the CachyOS flow) so later prompted
    # steps such as autoremove do not re-prompt mid-review.
    sudo -v || exit "$?"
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
