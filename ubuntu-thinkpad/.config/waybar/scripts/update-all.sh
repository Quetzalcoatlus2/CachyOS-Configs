#!/usr/bin/env bash
# Ubuntu counterpart of the CachyOS update-all.sh flow, using APT-native
# equivalents for each phase (paru/pacman have no Ubuntu meaning):
#   counts -> refresh -> upgrade -> autoremove review -> cache report ->
#   .dpkg-* conffile leftovers -> deleted-library diagnostic ->
#   kernel/reboot check -> summary.
# Designed to mirror the CachyOS script's safety properties: inspections are
# read-only simulations, removals are prompted, only allowlisted background
# services restart automatically, and reboots are never initiated.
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

if [[ -t 1 && -z ${NO_COLOR:-} ]]; then
    BOLD=$'\e[1m'
    DIM=$'\e[2m'
    RED=$'\e[31m'
    GREEN=$'\e[32m'
    YELLOW=$'\e[33m'
    BLUE=$'\e[34m'
    CYAN=$'\e[36m'
    RESET=$'\e[0m'
else
    BOLD='' DIM='' RED='' GREEN='' YELLOW='' BLUE='' CYAN='' RESET=''
fi

section() {
    printf '\n%s\n' "${BOLD}${BLUE}== $* ==${RESET}"
    printf '%s\n' "${DIM}────────────────────────────────────────────────────────────${RESET}"
}
info() { printf '%s\n' "${CYAN}•${RESET} $*"; }
ok()   { printf '%s\n' "${GREEN}✓${RESET} $*"; }
warn() { printf '%s\n' "${YELLOW}!${RESET} $*" >&2; }
err()  { printf '%s\n' "${RED}✗${RESET} $*" >&2; }

finish() {
    local rc=$?
    trap - EXIT
    [[ -n $WORKDIR ]] && rm -rf -- "$WORKDIR"
    exec 9>&-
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

# One workflow at a time (mirrors the CachyOS lock): a second click on the
# widget while an update is running must not start a competing APT run.
LOCK_DIR="${XDG_RUNTIME_DIR:-$HOME/.cache}"
if [[ ! -d $LOCK_DIR ]] && ! mkdir -p -- "$LOCK_DIR"; then
    err "Cannot create lock directory: $LOCK_DIR"
    exit 1
fi
LOCK_FILE="$LOCK_DIR/waybar-update-all-$(id -u).lock"
if ! exec 9>"$LOCK_FILE"; then
    err "Cannot create workflow lock: $LOCK_FILE"
    exit 1
fi
if ! flock -n 9; then
    err "Another update workflow is already running."
    exit 1
fi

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

# Simulation-based counts, mirroring collect_counts() on CachyOS. The
# simulation itself is split out so the initial run can overlap the banner.
run_simulation() {
    apt-get -s --with-new-pkgs upgrade >"$1" 2>"$1.err"
}

count_simulation() {
    local out=$1 rc=$2 message
    SIM_OUT=$out
    C_TOTAL=0
    C_SECURITY=0
    if (( rc == 0 )); then
        C_TOTAL=$(grep -c '^Inst ' "$out" || true)
        C_SECURITY=$(grep -c -- '-security' "$out" || true)
    else
        message=$(head -n 1 "$out.err" 2>/dev/null)
        warn "APT simulation unavailable (exit $rc)${message:+: $message}; counts shown as 0."
        ERRORS+=("APT simulation failed (exit $rc)${message:+: $message}")
    fi
}

collect_counts() {
    run_simulation "$1"
    count_simulation "$1" $?
}

check_other_updaters() {
    local found=0 name line
    local widget_poll='^[0-9]+[[:space:]]+([^[:space:]]*/)?apt-get -s --with-new-pkgs upgrade$'
    if command -v fuser >/dev/null 2>&1 && fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1; then
        err "DPKG database lock is held: /var/lib/dpkg/lock-frontend"
        found=1
    fi
    # PackageKit and unattended-upgrade's shutdown helper can be idle;
    # their actual DPKG work is covered by the lock check and dpkg.
    for name in apt-get apt dpkg aptitude synaptic; do
        while IFS= read -r line; do
            [[ -n $line ]] || continue
            # The Waybar count uses a read-only APT simulation, not an upgrade.
            if [[ $name == apt-get && $line =~ $widget_poll ]]; then
                continue
            fi
            err "Another updater is running: $line"
            found=1
        done < <(pgrep -a -x "$name" 2>/dev/null || true)
    done
    (( found == 0 ))
}

auth_sudo() {
    info "Administrative privileges are required for the upgrade and maintenance steps."
    sudo -v || { err "sudo authentication failed."; return 1; }
}

show_banner() {
    [[ ${UPDATE_ALL_NO_BANNER:-0} != 1 && -t 1 ]] || return 0
    local fastfetch_path
    fastfetch_path=$(command -v fastfetch 2>/dev/null) || return 0
    # Mirror ~/.zshrc: keep zsh alive so fastfetch reports zsh as the shell.
    if command -v zsh >/dev/null 2>&1; then
        zsh -f -c 'FORCE_COLOR=1 "$1" 2>/dev/null; :' _ "$fastfetch_path" || true
    else
        FORCE_COLOR=1 "$fastfetch_path" 2>/dev/null || true
    fi
    printf '\n'
}

print_counts() {
    printf '  %-24s %s\n' "APT updates" "$C_TOTAL"
    printf '  %-24s %s\n' "Security updates" "$C_SECURITY"
    if (( C_SECURITY > 0 )) && [[ -n $SIM_OUT && -f $SIM_OUT ]]; then
        printf 'Security updates in plan:\n'
        awk '/^Inst / && /-security/ {printf "  %s\n", $2}' "$SIM_OUT" | head -n 20
    fi
    if [[ -n $SIM_OUT && -f $SIM_OUT ]] && grep -q '^The following packages have been kept back:' "$SIM_OUT"; then
        printf 'Kept back (not upgraded by default):\n'
        awk '/^The following packages have been kept back:/ {f=1; next} f && NF == 0 {exit} f {print "  "$0}' "$SIM_OUT" | head -n 20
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
        info "[dry-run] Would offer to remove these with: sudo NEEDRESTART_MODE=l apt-get autoremove"
        AUTOREMOVE_STATUS="dry-run ($count listed)"
        return
    fi
    if ! ask_yes_no "Remove these autoremovable packages with apt-get autoremove?"; then
        info "Autoremove skipped."
        AUTOREMOVE_STATUS="skipped ($count pending)"
        return
    fi
    if sudo NEEDRESTART_MODE=l apt-get autoremove; then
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
    if (( DIFF_COLOR )) && command -v less >/dev/null 2>&1 && [[ -t 1 ]]; then
        diff -u --color=always -- "$old" "$new" | less -R
    elif (( DIFF_COLOR )); then
        diff -u --color=always -- "$old" "$new" | head -n 60 || true
    elif command -v less >/dev/null 2>&1 && [[ -t 1 ]]; then
        diff -u -- "$old" "$new" | less -R
    else
        diff -u -- "$old" "$new" 2>/dev/null | head -n 60 || true
    fi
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

# Saved previous conffile version (.dpkg-old): mirror of the .pacsave flow.
# Restoring overwrites the current file with the saved one, so it backs the
# current file up first (same .pacorig.<timestamp> scheme as .dpkg-new).
review_one_dpkg_old() {
    local file=$1
    local base=${file%.dpkg-old}
    local action backup

    printf '\n%s\n' "$file"
    if [[ -f $base ]]; then
        show_diff "$base" "$file"
    else
        warn "No current $base exists; this is a saved configuration from a removed package."
    fi

    while :; do
        printf 'Action [r]estore / [e]dit save / [v]iew save / [d]elete save / [s]kip / [q]uit: '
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
                        info "Restore cancelled."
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
                        ok "Restored $base (backup: $backup)."
                    else
                        ok "Created $base from $file."
                    fi
                else
                    warn "Restore failed; $file was left in place."
                fi
                return
                ;;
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


restart_safe_user_service() {
    local unit=$1 metadata
    case $unit in
        tracker-miner-fs-3.service|tracker-extract-3.service) ;;
        *) return 2 ;;
    esac

    metadata=$(systemctl --user show "$unit" -p Id -p RefuseManualStop \
        -p RequiredBy -p RequisiteOf -p BoundBy -p ConsistsOf \
        -p PropagatesStopTo -p OnSuccess -p OnFailure) || return 2
    # Even an allowlisted unit is unsafe if stopping it can affect other units.
    grep -Fxq "Id=$unit" <<< "$metadata" || return 2
    grep -Fxq 'RefuseManualStop=no' <<< "$metadata" || return 2
    if grep -Eq '^(RequiredBy|RequisiteOf|BoundBy|ConsistsOf|PropagatesStopTo|OnSuccess|OnFailure)=.+' <<< "$metadata"; then
        return 2
    fi
    systemctl --user is-active --quiet "$unit" || return 2
    if systemctl --user try-restart "$unit" &&
        systemctl --user is-active --quiet "$unit"; then
        return 0
    fi
    return 1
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
        info "[dry-run] Would check processes using deleted files and restart only safe background services."
        SERVICE_STATUS="dry-run ($failed_count failed unit(s))"
        return
    fi
    if ! command -v lsof >/dev/null 2>&1; then
        warn "lsof is missing; deleted-library detection is unavailable."
        SERVICE_STATUS="lsof missing"
        return
    fi
    local deleted_pids
    deleted_pids=$(lsof +L1 -nP -Fpn 2>/dev/null | awk '/^p[0-9]+/ {pid=substr($0,2)} /^n\/usr\/.*\(deleted\)$/ && pid {seen[pid]=1} END {for (p in seen) print p}' | sort -u)
    local count=0
    if [[ -z $deleted_pids ]]; then
        ok "No processes use deleted libraries."
        SERVICE_STATUS="0 process(es) using deleted files"
        (( failed_count )) && SERVICE_STATUS+=", $failed_count previously failed unit(s)"
        return
    fi
    count=$(printf '%s\n' "$deleted_pids" | wc -l)
    warn "$count process(es) use deleted files (updated libraries/binaries):"
    local pid comm unit cg uid active_user_service self_cgroup
    uid=$(id -u)
    active_user_service="^/user\\.slice/user-$uid\\.slice/user@$uid\\.service/([^/]+\\.slice/)*([^/]+\\.service)(/|$)"
    self_cgroup=$(awk -F: '$1 == "0" {print $3; exit}' "/proc/$$/cgroup")
    local -a user_units=()
    local restarted=0 unsuccessful=0 skipped=0 unresolved=0
    for pid in $deleted_pids; do
        comm=$(tr -d '\0' <"/proc/$pid/comm" 2>/dev/null || printf 'pid %s' "$pid")
        printf '  %s (pid %s)\n' "$comm" "$pid"
        cg=$(awk -F: '$1 == "0" {print $3; exit}' "/proc/$pid/cgroup" 2>/dev/null)
        if [[ $cg =~ $active_user_service ]]; then
            unit=${BASH_REMATCH[2]}
            case " ${user_units[*]} " in
                *" $unit "*) ;;
                *) user_units+=("$unit") ;;
            esac
        else
            unresolved=$((unresolved + 1))
        fi
    done
    if (( ${#user_units[@]} > 0 )); then
        local u restart_rc
        for u in "${user_units[@]}"; do
            restart_rc=2
            if [[ -n $self_cgroup && "$self_cgroup/" != *"/$u/"* ]]; then
                restart_rc=0
                restart_safe_user_service "$u" || restart_rc=$?
            fi
            case $restart_rc in
                0) ok "Restarted $u."; restarted=$((restarted + 1)) ;;
                2) info "Deferred $u; not verified safe to restart."; skipped=$((skipped + 1)) ;;
                *) warn "Restart of $u failed."; unsuccessful=$((unsuccessful + 1)) ;;
            esac
        done
    fi
    if (( restarted == 0 && unsuccessful == 0 && skipped == 0 )); then
        info "Restart those processes (or reboot) when convenient; nothing was restarted automatically."
    fi
    SERVICE_STATUS="$restarted restarted, $unsuccessful unsuccessful, $skipped deferred, $unresolved process(es) need manual review"
    (( failed_count )) && SERVICE_STATUS+=", $failed_count previously failed unit(s)"
}

kernel_check() {
    section "Kernel and reboot check"
    local running newest kernel_reboot=0 fwupd_reboot=0
    running=$(uname -r)
    newest=$(find /boot -maxdepth 1 -name 'vmlinuz-*' 2>/dev/null | sort -V | tail -n 1 | sed 's/.*vmlinuz-//')
    if [[ -n $newest ]]; then
        info "Installed kernel images:"
        local img
        while IFS= read -r img; do
            printf '  %s\n' "${img##*/vmlinuz-}"
        done < <(find /boot -maxdepth 1 -name 'vmlinuz-*' 2>/dev/null | sort -V)
    fi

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

export EDITOR="${EDITOR:-micro}"
export VISUAL="${VISUAL:-$EDITOR}"

if command -v diff >/dev/null 2>&1 && diff --help 2>/dev/null | grep -q -- '--color'; then
    DIFF_COLOR=1
else
    DIFF_COLOR=0
fi

printf 'Ubuntu package updates\nPrivate builds, Snap and Flatpak are not included.\n'

section "Updater check"
if ! check_other_updaters; then
    UPGRADE_STATUS="not started (updater busy)"
    ERRORS+=("Workflow aborted because another updater is running.")
    print_summary
    exit 1
fi
ok "No other updater is running."

# Check first so the workflow cannot mistake its own simulation for a competing updater.
run_simulation "$WORKDIR/initial.out" &
SIM_PID=$!
show_banner

section "Available updates"
wait "$SIM_PID"
SIM_RC=$?
count_simulation "$WORKDIR/initial.out" "$SIM_RC"
INIT_TOTAL=$C_TOTAL
INIT_SECURITY=$C_SECURITY
print_counts
if (( dry_run )); then
    section "Upgrade plan (simulation)"
    cat "$WORKDIR/initial.out"
    info "[dry-run] Would run: sudo apt-get -o APT::Update::Error-Mode=any update && sudo NEEDRESTART_MODE=l apt-get --with-new-pkgs upgrade"
    UPGRADE_STATUS="skipped (dry-run)"
else
    if ! auth_sudo; then
        UPGRADE_STATUS="not started (sudo failed)"
        ERRORS+=("Workflow aborted because sudo authentication failed.")
        print_summary
        exit 1
    fi
    section "Refresh indexes"
    sudo apt-get -o APT::Update::Error-Mode=any update || exit "$?"
    printf '\nReview the upgrade plan below; APT will ask before installing.\n'
    # Keep the distribution's needrestart hook report-only for this workflow.
    sudo NEEDRESTART_MODE=l apt-get --with-new-pkgs upgrade || exit "$?"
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
