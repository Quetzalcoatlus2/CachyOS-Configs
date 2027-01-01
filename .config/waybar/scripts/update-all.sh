#!/usr/bin/env bash
# One-click system update and maintenance workflow for the Waybar update widget.
#
# The window opens with the same fastfetch banner as a normal foot terminal.
#
# Sequence:
#   1. refuse to run alongside another package transaction
#   2. report repository, AUR/devel and optional Flatpak updates
#   3. let Paru present Arch news and the coloured upgrade plan
#   4. run the combined repository + AUR upgrade
#   5. offer orphan removal
#   6. report package-cache candidates and leave cleanup to paccache.timer
#   7. review .pacnew/.pacsave files
#   8. automatically restart affected active services
#   9. compare the running kernel with its installed package and check fwupd
#  10. refresh Waybar and print the result
#
# Usage: update-all.sh [--dry-run] [--help]

set -u

usage() {
    cat <<'EOF'
Usage: update-all.sh [--dry-run] [--help]

  --dry-run, -n   Inspect and report only; change nothing.
  --help, -h      Show this help.

Environment:
  UPDATE_ALL_NO_PAUSE=1   Do not wait for a key before closing.
  UPDATE_ALL_NO_BANNER=1  Do not print the fastfetch banner.
  NO_COLOR=1              Disable ANSI colours.
EOF
}

DRY_RUN=0
case "${1:-}" in
    -n|--dry-run) DRY_RUN=1 ;;
    -h|--help) usage; exit 0 ;;
    '') ;;
    *) usage >&2; exit 2 ;;
esac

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
warn() { printf '%s\n' "${YELLOW}!${RESET} $*"; }
err()  { printf '%s\n' "${RED}✗${RESET} $*" >&2; }

PAUSE=1
[[ ${UPDATE_ALL_NO_PAUSE:-0} == 1 ]] && PAUSE=0
SHOW_BANNER=1
[[ ${UPDATE_ALL_NO_BANNER:-0} == 1 || ! -t 1 ]] && SHOW_BANNER=0
WORKDIR=""

# Reuse the fastfetch config and FORCE_COLOR=1 invocation from ~/.zshrc. zsh
# must stay alive while fastfetch runs so the Shell module reports zsh instead
# of the bash workflow; without the trailing ":" zsh execs fastfetch and the
# parent becomes bash.
show_banner() {
    (( SHOW_BANNER )) || return 0

    local fastfetch_path
    fastfetch_path=$(command -v fastfetch 2>/dev/null) || return 0

    if command -v zsh >/dev/null 2>&1; then
        zsh -f -c 'FORCE_COLOR=1 "$1" 2>/dev/null; :' _ "$fastfetch_path" || true
    else
        FORCE_COLOR=1 "$fastfetch_path" 2>/dev/null || true
    fi
    printf '\n'
}

# shellcheck disable=SC2329 # invoked indirectly via the EXIT trap below
cleanup() {
    local rc=$?
    trap - EXIT INT TERM
    [[ -n $WORKDIR ]] && rm -rf -- "$WORKDIR"
    if (( PAUSE )) && [[ -t 0 && -t 1 ]]; then
        printf '\n%sPress any key to close...%s' "$DIM" "$RESET"
        read -r -n 1 -s _ || true
        printf '\n'
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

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

WORKDIR=$(mktemp -d "${TMPDIR:-/tmp}/waybar-update-all.XXXXXX") || exit 1

# Print the banner before setting EDITOR, matching ~/.zshrc where fastfetch runs
# before the editor exports.
show_banner

# Keep the editor usable for Paru PKGBUILD review and sudo -e.
export EDITOR="${EDITOR:-micro}"
export VISUAL="${VISUAL:-$EDITOR}"

if command -v diff >/dev/null 2>&1 && diff --help 2>/dev/null | grep -q -- '--color'; then
    DIFF_COLOR=1
else
    DIFF_COLOR=0
fi

# Cache written by check-updates.sh on every successful check.
SNAPSHOT_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/waybar-updates/snapshot"

# Globals filled by collect_counts or load_cached_counts.
C_REPO=0
C_AUR=0
C_FLATPAK=0
C_DEVEL=0
C_DEVEL_KNOWN=0
C_TOTAL=0
C_ERRORS=()
C_WARNINGS=()
C_PACKAGES=()
C_CHECKED_LOCAL=""
C_CHECKED_AGE=""
C_CACHE_AGE=0
FLATPAK_AVAILABLE=0

# Result globals.
INIT_AVAILABLE=0
INIT_FROM_CACHE=0
INIT_REPO=0
INIT_AUR=0
INIT_FLATPAK=0
INIT_TOTAL=0
FINAL_REPO=0
FINAL_AUR=0
FINAL_FLATPAK=0
FINAL_TOTAL=0
FINAL_ERRORS=()
LOCAL_SCENEFX_ERROR=""
UPGRADE_STATUS="not started"
ORPHAN_STATUS="not checked"
CACHE_STATUS="not checked"
PACNEW_REMAINING=0
SERVICE_FAILED=0
SERVICE_STATUS="not checked"
RESTART_UNITS=()
REBOOT_NEEDED=0
REBOOT_STATUS="not checked"
REVIEW_QUIT=0

# Overridable so the unit tests can exercise lock handling without depending
# on the host's real package database state (e.g. while a transaction waits at
# its confirmation prompt).
PACMAN_DB_LOCK="${PACMAN_DB_LOCK:-/var/lib/pacman/db.lck}"

check_other_updaters() {
    local found=0 name line
    if [[ -e $PACMAN_DB_LOCK ]]; then
        err "Pacman database lock exists: $PACMAN_DB_LOCK"
        found=1
    fi
    for name in paru pacman pikaur yay topgrade; do
        while IFS= read -r line; do
            [[ -n $line ]] || continue
            # checkupdates uses its own temporary pacman database; do not
            # mistake its short-lived pacman child for a system updater.
            [[ $name == pacman && $line == *checkup-db* ]] && continue
            # check-updates.sh runs these read-only paru queries hourly; they
            # hold no package lock and must not block clicking the widget.
            [[ $name == paru && ( $line == *" paru -Qum" || $line == *" paru -Qmq" ) ]] && continue
            err "Another updater is running: $line"
            found=1
        done < <(pgrep -a -x "$name" 2>/dev/null || true)
    done
    (( found == 0 ))
}

collect_counts() {
    local dir=$1
    local rc message

    mkdir -p -- "$dir"
    C_REPO=0
    C_AUR=0
    C_FLATPAK=0
    C_DEVEL=0
    C_DEVEL_KNOWN=1
    C_TOTAL=0
    C_ERRORS=()
    C_WARNINGS=()
    C_PACKAGES=()
    C_CHECKED_LOCAL=""
    C_CHECKED_AGE=""
    C_CACHE_AGE=0
    FLATPAK_AVAILABLE=0

    CHECKUPDATES_DB="$dir/checkup-db" checkupdates >"$dir/repo.out" 2>"$dir/repo.err"
    rc=$?
    case $rc in
        0) C_REPO=$(grep -c . "$dir/repo.out" 2>/dev/null || true) ;;
        2) C_REPO=0 ;;
        *)
            C_REPO=0
            message=$(head -n 1 "$dir/repo.err" 2>/dev/null)
            C_ERRORS+=("Repository check failed (exit $rc)${message:+: $message}")
            ;;
    esac

    paru -Qum >"$dir/aur.out" 2>"$dir/aur.err"
    rc=$?
    if (( rc == 0 )); then
        C_AUR=$(grep -c . "$dir/aur.out" 2>/dev/null || true)
    elif (( rc == 1 )) && ! grep -qiE 'error:|failed to|could not|unable to' "$dir/aur.err" 2>/dev/null; then
        C_AUR=0
    else
        C_AUR=0
        message=$(head -n 1 "$dir/aur.err" 2>/dev/null)
        C_ERRORS+=("AUR check failed (exit $rc)${message:+: $message}")
    fi

    C_DEVEL=$(paru -Qmq 2>/dev/null | grep -Ec -- '-(git|cvs|svn|bzr|darcs|hg|fossil)$' || true)

    if command -v flatpak >/dev/null 2>&1; then
        FLATPAK_AVAILABLE=1
        if flatpak remote-ls --updates --columns=application >"$dir/flatpak.out" 2>"$dir/flatpak.err"; then
            C_FLATPAK=$(grep -c . "$dir/flatpak.out" 2>/dev/null || true)
        elif grep -qiE 'no remote refs|no remotes' "$dir/flatpak.err" 2>/dev/null; then
            # Flatpak is installed but has no remotes configured; treat as empty.
            C_FLATPAK=0
        else
            C_FLATPAK=0
            message=$(head -n 1 "$dir/flatpak.err" 2>/dev/null)
            C_WARNINGS+=("Flatpak check failed${message:+: $message}")
        fi
    fi

    C_TOTAL=$((C_REPO + C_AUR + C_FLATPAK))
}

format_age() {
    local age=$1
    if (( age < 60 )); then
        printf '%ds ago' "$age"
    elif (( age < 3600 )); then
        printf '%dm ago' "$((age / 60))"
    elif (( age < 86400 )); then
        printf '%dh %dm ago' "$((age / 3600))" "$(((age % 3600) / 60))"
    else
        printf '%dd ago' "$((age / 86400))"
    fi
}

load_cached_counts() {
    local line value version="" seen_begin=0 seen_end=0
    local checked_epoch="" checked_local="" repo="" aur="" flatpak="" devel=""
    local flatpak_available=""
    local -a packages=()

    C_REPO=0
    C_AUR=0
    C_FLATPAK=0
    C_DEVEL=0
    C_DEVEL_KNOWN=0
    C_TOTAL=0
    C_ERRORS=()
    C_WARNINGS=()
    C_PACKAGES=()
    C_CHECKED_LOCAL=""
    C_CHECKED_AGE=""
    C_CACHE_AGE=0
    FLATPAK_AVAILABLE=0

    [[ -f $SNAPSHOT_FILE && -r $SNAPSHOT_FILE ]] || return 1

    while IFS= read -r line || [[ -n $line ]]; do
        if (( seen_begin )); then
            if [[ $line == packages_end ]]; then
                seen_end=1
                break
            fi
            [[ -n $line ]] && packages+=("$line")
            continue
        fi
        case $line in
            version=*) version=${line#version=} ;;
            checked_epoch=*) checked_epoch=${line#checked_epoch=} ;;
            checked_local=*) checked_local=${line#checked_local=} ;;
            repo=*) repo=${line#repo=} ;;
            aur=*) aur=${line#aur=} ;;
            flatpak=*) flatpak=${line#flatpak=} ;;
            devel=*) devel=${line#devel=} ;;
            flatpak_available=*) flatpak_available=${line#flatpak_available=} ;;
            flatpak_state=*) ;;
            packages_begin) seen_begin=1 ;;
            *) return 1 ;;
        esac
    done <"$SNAPSHOT_FILE"

    [[ $version == 1 ]] || return 1
    (( seen_begin && seen_end )) || return 1
    for value in "$checked_epoch" "$repo" "$aur" "$flatpak" "$devel" "$flatpak_available"; do
        [[ $value =~ ^[0-9]+$ ]] || return 1
    done
    (( flatpak_available == 0 || flatpak_available == 1 )) || return 1
    [[ -n $checked_local ]] || return 1
    [[ $checked_local != *[$'\n\r\e']* ]] || return 1

    C_REPO=$repo
    C_AUR=$aur
    C_FLATPAK=$flatpak
    C_DEVEL=$devel
    C_DEVEL_KNOWN=1
    C_TOTAL=$((C_REPO + C_AUR + C_FLATPAK))
    C_PACKAGES=("${packages[@]}")
    C_CHECKED_LOCAL=$checked_local
    FLATPAK_AVAILABLE=$flatpak_available

    local now age
    now=$(date +%s)
    age=$((now - checked_epoch))
    (( age < 0 )) && age=0
    C_CACHE_AGE=$age
    C_CHECKED_AGE=$(format_age "$age")
    return 0
}

print_pending_packages() {
    local line
    local -a repo=() aur=() flatpak=()
    for line in "${C_PACKAGES[@]}"; do
        case $line in
            '[repo] '*) repo+=("${line#\[repo\] }") ;;
            '[aur] '*) aur+=("${line#\[aur\] }") ;;
            '[flatpak] '*) flatpak+=("${line#\[flatpak\] }") ;;
        esac
    done
    printf '\n'
    if (( ${#repo[@]} > 0 )); then
        printf '  Repository (%d):\n' "${#repo[@]}"
        printf '    %s\n' "${repo[@]}"
    fi
    if (( ${#aur[@]} > 0 )); then
        printf '  AUR (%d):\n' "${#aur[@]}"
        printf '    %s\n' "${aur[@]}"
    fi
    if (( ${#flatpak[@]} > 0 )); then
        printf '  Flatpak (%d):\n' "${#flatpak[@]}"
        printf '    %s\n' "${flatpak[@]}"
    fi
}

print_counts() {
    printf '  %-24s %s\n' "Repository updates" "$C_REPO"
    if (( C_DEVEL_KNOWN && C_DEVEL > 0 )); then
        printf '  %-24s %s (%s devel package(s) tracked; checked during upgrade)\n' \
            "AUR updates" "$C_AUR" "$C_DEVEL"
    else
        printf '  %-24s %s\n' "AUR updates" "$C_AUR"
    fi
    if (( FLATPAK_AVAILABLE )); then
        printf '  %-24s %s\n' "Flatpak updates" "$C_FLATPAK"
    else
        printf '  %-24s %s\n' "Flatpak" "not installed (optional)"
    fi
    printf '  %-24s %s\n' "Total" "$C_TOTAL"
    if [[ -n $C_CHECKED_LOCAL ]]; then
        printf '  %-24s %s (%s)\n' "Last checked" "$C_CHECKED_LOCAL" "$C_CHECKED_AGE"
    fi

    if (( ${#C_PACKAGES[@]} > 0 )); then
        print_pending_packages
    fi

    for message in "${C_WARNINGS[@]}"; do
        warn "$message"
    done
    for message in "${C_ERRORS[@]}"; do
        err "$message"
    done
}

auth_sudo() {
    (( EUID == 0 )) && return 0
    info "Administrative privileges are required for the upgrade and maintenance steps."
    if ! sudo -v; then
        err "sudo authentication failed."
        return 1
    fi
}

ask_yes_no() {
    local prompt=$1 answer
    printf '%s [y/N] ' "$prompt"
    read -r answer || answer=""
    case $answer in
        y|Y|yes|YES) return 0 ;;
        *) return 1 ;;
    esac
}

show_diff() {
    local old=$1 new=$2
    if cmp -s -- "$old" "$new"; then
        info "Files are identical."
        return 0
    fi
    if (( DIFF_COLOR )); then
        if command -v less >/dev/null 2>&1 && [[ -t 1 ]]; then
            diff -u --color=always -- "$old" "$new" | less -R
        else
            diff -u --color=always -- "$old" "$new" || true
        fi
    else
        if command -v less >/dev/null 2>&1 && [[ -t 1 ]]; then
            diff -u -- "$old" "$new" | less -R
        else
            diff -u -- "$old" "$new" || true
        fi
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

# libalpm logs "pkg: local (x) is newer than repo (y)" when the installed
# package is newer than the first repo that provides it. With the CachyOS v3
# overlay, core/extra/testing and the generic cachyos repo this is expected:
# pacman-filtered already adds the newest available repo version as an explicit
# target. Paru prefixes these libalpm notices with "::" on stderr, so drop only
# those lines and keep real warnings and errors.
filter_paru_stderr() {
    gawk '
        BEGIN {
            RS = "[\r\n]"
        }
        {
            clean = $0
            gsub(/\033\[[0-9;]*[A-Za-z]/, "", clean)
            if (clean ~ /^(::|warning:) .*: local \([^)]*\) is newer than /) {
                next
            }
            printf "%s%s", $0, RT
            fflush()
        }
    '
}


review_one_pacnew() {
    local file=$1
    local base=${file%.pacnew}
    local action answer backup

    printf '\n%s%s%s\n' "$BOLD" "$file" "$RESET"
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
                        err "Could not create backup $backup; $file was left in place."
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
                    err "Replacement failed; $file was left in place."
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
                    err "Could not remove $file."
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

review_one_pacsave() {
    local file=$1
    local base=${file%.pacsave}
    local action

    printf '\n%s%s%s\n' "$BOLD" "$file" "$RESET"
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
                if [[ -e $base || -L $base ]]; then
                    warn "Current path $base already exists; refusing to overwrite it. Merge manually or use the .pacnew flow."
                    continue
                fi
                if ! ask_yes_no "Restore $file to $base?"; then
                    info "Restore cancelled."
                    continue
                fi
                if sudo cp -a -- "$file" "$base" && sudo rm -f -- "$file"; then
                    ok "Restored $base from $file."
                else
                    err "Restore failed; $file was left in place."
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
                    err "Could not delete $file."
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

review_configs() {
    section "Configuration file review"
    local -a candidates=()
    if command -v pacdiff >/dev/null 2>&1; then
        mapfile -t candidates < <(pacdiff -o 2>/dev/null || true)
    else
        mapfile -t candidates < <(find /etc -xdev \( -name '*.pacnew' -o -name '*.pacsave' \) -print 2>/dev/null | LC_ALL=C sort)
    fi

    PACNEW_REMAINING=${#candidates[@]}
    if (( PACNEW_REMAINING == 0 )); then
        ok "No .pacnew or .pacsave files found."
        return
    fi

    printf 'Pending configuration files (%d):\n' "$PACNEW_REMAINING"
    printf '  %s\n' "${candidates[@]}"

    if (( DRY_RUN )); then
        info "[dry-run] Would review each file above interactively."
        return
    fi

    warn "Review carefully before replacing a file; packaged defaults can drop local settings."
    REVIEW_QUIT=0
    local file
    for file in "${candidates[@]}"; do
        [[ -e $file ]] || continue
        case $file in
            *.pacnew) review_one_pacnew "$file" ;;
            *.pacsave) review_one_pacsave "$file" ;;
        esac
        (( REVIEW_QUIT )) && break
    done

    if command -v pacdiff >/dev/null 2>&1; then
        mapfile -t candidates < <(pacdiff -o 2>/dev/null || true)
    else
        mapfile -t candidates < <(find /etc -xdev \( -name '*.pacnew' -o -name '*.pacsave' \) -print 2>/dev/null | LC_ALL=C sort)
    fi
    PACNEW_REMAINING=${#candidates[@]}
    if (( PACNEW_REMAINING > 0 )); then
        warn "$PACNEW_REMAINING configuration file(s) still need review."
    else
        ok "All configuration files reviewed."
    fi
}

review_orphans() {
    section "Orphan packages"
    local -a orphans=()
    mapfile -t orphans < <(/usr/bin/pacman -Qtdq 2>/dev/null || true)

    if (( ${#orphans[@]} == 0 )); then
        ok "No orphan packages found."
        ORPHAN_STATUS="none"
        return
    fi

    printf 'Orphan packages (%d):\n' "${#orphans[@]}"
    printf '  %s\n' "${orphans[@]}"

    if (( DRY_RUN )); then
        info "[dry-run] Would offer to remove these with: sudo pacman -Rns"
        ORPHAN_STATUS="dry-run (${#orphans[@]} listed)"
        return
    fi

    if ! ask_yes_no "Remove these orphan packages with pacman -Rns?"; then
        info "Orphan removal skipped."
        ORPHAN_STATUS="skipped (${#orphans[@]} pending)"
        return
    fi

    if sudo /usr/bin/pacman -Rns "${orphans[@]}"; then
        ok "Removed ${#orphans[@]} orphan package(s)."
        ORPHAN_STATUS="removed ${#orphans[@]}"
    else
        err "Orphan removal failed."
        ORPHAN_STATUS="removal failed"
    fi
}

review_cache() {
    section "Package cache"
    info "Retention policy: keep the 3 most recent versions of each package; keep anything newer than 30 days."
    info "AUR build caches are separate; use 'paru -Sc' explicitly if they need cleaning."
    info "Deletion is delegated to paccache.timer, which already uses this policy."

    if (( DRY_RUN )); then
        info "[dry-run] Would list candidates with: sudo paccache -d -k 3 --min-mtime '30 days ago'"
        CACHE_STATUS="dry-run"
        return
    fi

    local dry="$WORKDIR/paccache.dry"
    # shellcheck disable=SC2024 # $dry is a user-owned temp file; sudo only runs paccache itself
    if ! sudo paccache -d -k 3 --min-mtime '30 days ago' >"$dry" 2>&1; then
        err "paccache dry run failed:"
        sed -n '1,40p' "$dry" >&2
        CACHE_STATUS="check failed"
        return
    fi

    printf '%s\n' "$(cat "$dry")"

    local candidate_count=""
    candidate_count=$(sed -n 's/.*finished dry run: \([0-9][0-9]*\) candidates.*/\1/p' "$dry" | tail -n 1)

    if [[ -z $candidate_count ]]; then
        if grep -q 'no candidate packages' "$dry"; then
            ok "No cache candidates under the retention policy."
            CACHE_STATUS="nothing to remove"
        else
            warn "Could not parse the paccache candidate count; review the listing above."
            CACHE_STATUS="candidates listed for paccache.timer"
        fi
        return
    fi

    if (( candidate_count == 0 )); then
        ok "No cache candidates under the retention policy."
        CACHE_STATUS="nothing to remove"
        return
    fi

    info "$candidate_count candidate package(s) left for paccache.timer; no files were deleted now."
    CACHE_STATUS="$candidate_count candidate(s) pending for paccache.timer"
}

_update_restart_permitted() {
    local current metadata property value name index=0
    local -a queue=("$1") words=()
    local -A visited=()
    shift

    while (( index < ${#queue[@]} )); do
        (( index < 512 )) || return 1
        current=${queue[$index]}
        index=$((index + 1))
        [[ -n ${visited[$current]:-} ]] && continue
        visited[$current]=1

        metadata=$("$@" show "$current" \
            -p Names -p RefuseManualStop -p RequiredBy -p RequisiteOf \
            -p BoundBy -p ConsistsOf -p PropagatesStopTo \
            2>/dev/null) || return 1
        [[ $metadata == *Names=* ]] || return 1

        while IFS='=' read -r property value; do
            case $property in
                Names)
                    read -r -a words <<< "$value"
                    (( ${#words[@]} )) || return 1
                    for name in "${words[@]}"; do
                        case $name in
                            dbus*|systemd-*|user@*|user-runtime-dir@*|session-*|*.scope|\
                            ly*|display-manager*|gdm*|sddm*|lightdm*|greetd*|lxdm*|xdm*|\
                            seatd*|polkit*|accounts-daemon*|NetworkManager*|\
                            wpa_supplicant*|iwd*|connman*|dhcpcd*|sshd*|ssh.service|\
                            udisks2*|lvm*|dm-event*|multipath*|cryptsetup*|\
                            sway*|app-*sway*|waybar*|foot*|app-*foot*|\
                            graphical*.target|\
                            snapper*|paccache*|limine-snapper-*|\
                            btrfs*|fstrim*|logrotate*|man-db*|plocate-*|updatedb*|\
                            fwupd*|packagekit*|cachyos-rate-mirrors*|bluetooth*|\
                            postgresql*|mysql*|mariadb*|mongodb*|redis*|\
                            docker*|podman*|containerd*|libvirt*|virtqemud*|qemu*|kvm*)
                                return 1 ;;
                        esac
                    done
                    ;;
                RefuseManualStop)
                    [[ $value == yes ]] && return 1
                    ;;
                RequiredBy|RequisiteOf|BoundBy|ConsistsOf|PropagatesStopTo)
                    read -r -a words <<< "$value"
                    queue+=("${words[@]}")
                    ;;
            esac
        done <<< "$metadata"
    done
    return 0
}

service_diagnostic() {
    section "Service restart diagnostic"

    local -a failed=()
    mapfile -t failed < <(
        systemctl --failed --no-legend --plain 2>/dev/null || true
    )
    SERVICE_FAILED=${#failed[@]}
    RESTART_UNITS=()

    if (( SERVICE_FAILED )); then
        warn "Failed system units:"
        printf '  %s\n' "${failed[@]}"
    fi

    if (( DRY_RUN )); then
        info "[dry-run] Would detect and restart affected active services."
        SERVICE_STATUS="dry-run (${SERVICE_FAILED} failed unit(s))"
        return 0
    fi

    if ! command -v lsof >/dev/null 2>&1; then
        warn "lsof is missing; service restart detection is unavailable."
        SERVICE_STATUS="lsof missing"
        return 0
    fi

    local out="$WORKDIR/restart-lsof.out"
    local errors="$WORKDIR/restart-lsof.err"
    local scan_rc=0
    local inspection_warnings=0
    local -a privileged=()
    (( EUID == 0 )) || privileged=(sudo)

    "${privileged[@]}" lsof +L1 -F pn >"$out" 2>"$errors" || scan_rc=$?

    if (( scan_rc > 1 )) ||
       { (( scan_rc != 0 )) && [[ ! -s $out && -s $errors ]]; }; then
        warn "Service inspection failed; no automatic restarts attempted."
        cat "$errors" >&2
        SERVICE_STATUS="inspection failed"
        return 0
    fi

    if [[ -s $errors ]]; then
        # lsof always complains about the session's FUSE mounts; they cannot
        # hold services or replaced libraries, so do not flag them as a
        # degraded inspection.  Anything else remains a real warning.
        if grep -qvE '^lsof: WARNING: can.t stat\(\) fuse\.|^[[:space:]]+Output information may be incomplete\.$' "$errors"; then
            inspection_warnings=1
            warn "lsof reported warnings; inspection may be incomplete."
            cat "$errors" >&2
        else
            info "lsof skipped FUSE mounts (gvfsd-fuse, portal); no service can live there."
        fi
    fi

    local uid self_cgroup pid cgroup component unit scope key comm
    local restarted=0 unsuccessful=0 skipped=0 unresolved=0
    local -a components=() ctl=()
    local -A candidates=()

    uid=$(id -u)
    self_cgroup=$(awk -F: '$1 == "0" {print $3; exit}' "/proc/$$/cgroup")

    while IFS= read -r pid; do
        [[ $pid =~ ^[0-9]+$ ]] || continue
        [[ -d /proc/$pid ]] || continue

        if (( pid == 1 )); then
            warn "PID 1 holds replaced files; reboot manually when convenient."
            unresolved=$((unresolved + 1))
            continue
        fi

        cgroup=$(awk -F: '$1 == "0" {print $3; exit}' \
            "/proc/$pid/cgroup" 2>/dev/null)
        unit=""
        scope=system

        if [[ -z $cgroup ]]; then
            warn "Cannot resolve PID $pid; left for manual review."
            unresolved=$((unresolved + 1))
            continue
        fi

        if [[ $cgroup =~ /user@([0-9]+)\.service(/|$) ]]; then
            if [[ ${BASH_REMATCH[1]} != "$uid" ]]; then
                warn "PID $pid belongs to another user's manager; not restarted."
                unresolved=$((unresolved + 1))
                continue
            fi
            scope=user
        fi

        IFS=/ read -r -a components <<< "$cgroup"
        for component in "${components[@]}"; do
            [[ $component == *.service ]] && unit=$component
        done

        if [[ -z $unit || $unit == user@*.service ]]; then
            comm=$(tr -d '\0' < "/proc/$pid/comm" 2>/dev/null || true)
            info "PID $pid${comm:+ ($comm)} is an application/session, not a restartable service."
            unresolved=$((unresolved + 1))
            continue
        fi

        if [[ "/${self_cgroup#/}/" == *"/$unit/"* ]]; then
            warn "Skipping $unit: restarting it could terminate this updater."
            unresolved=$((unresolved + 1))
            continue
        fi

        candidates["$scope:$unit"]=1
    done < <(
        awk '
            /^p/ {pid = substr($0, 2)}
            /^n\/usr\// {if (pid != "") print pid}
        ' "$out" | sort -nu
    )

    for key in "${!candidates[@]}"; do
        RESTART_UNITS+=("$key")
    done

    if (( ${#RESTART_UNITS[@]} )); then
        warn "Automatically restarting affected services; network/audio may briefly disconnect."
    fi

    for key in "${RESTART_UNITS[@]}"; do
        scope=${key%%:*}
        unit=${key#*:}

        if [[ $scope == user ]]; then
            ctl=(systemctl --user)
        else
            ctl=("${privileged[@]}" systemctl)
        fi

        if ! _update_restart_permitted "$unit" "${ctl[@]}"; then
            warn "Not auto-restarting $scope/$unit: protected service, protected dependent, or inspection unavailable."
            skipped=$((skipped + 1))
            continue
        fi

        if ! "${ctl[@]}" is-active --quiet "$unit"; then
            info "Skipped inactive service: $scope/$unit"
            skipped=$((skipped + 1))
            continue
        fi

        info "Restarting $scope/$unit"
        if "${ctl[@]}" try-restart "$unit" &&
           "${ctl[@]}" is-active --quiet "$unit"; then
            ok "Restart completed: $scope/$unit"
            restarted=$((restarted + 1))
        else
            warn "Restart failed or service is no longer active: $scope/$unit"
            unsuccessful=$((unsuccessful + 1))
        fi
    done

    SERVICE_STATUS="$restarted restarted, $unsuccessful unsuccessful, $skipped skipped, $unresolved process(es) need manual review"
    (( SERVICE_FAILED )) && SERVICE_STATUS+=", $SERVICE_FAILED previously failed unit(s)"
    (( inspection_warnings )) && SERVICE_STATUS+=", inspection warnings"

    info "$SERVICE_STATUS"
    return 0
}


kernel_check() {
    section "Kernel and reboot check"
    local running pkg installed kernel_reboot=0 fwupd_reboot=0 owner_verified=0
    running=$(uname -r)
    pkg=""

    if [[ -e /usr/lib/modules/$running/vmlinuz ]]; then
        pkg=$(/usr/bin/pacman -Qoq "/usr/lib/modules/$running/vmlinuz" 2>/dev/null || true)
        [[ -n $pkg ]] && owner_verified=1
    fi

    if [[ -z $pkg ]]; then
        local name version
        while read -r name version; do
            [[ $name == linux* ]] || continue
            if [[ $running == "$version" || $running == "$version"-* ]]; then
                pkg=$name
                installed=$version
                break
            fi
        done < <(/usr/bin/pacman -Q 2>/dev/null)
    fi

    if [[ -n $pkg ]]; then
        installed=$(/usr/bin/pacman -Q "$pkg" 2>/dev/null | awk '{print $2}')
        # RC packages have versions like 7.4.rc1-2 while uname reports
        # 7.4.0-rc1-2-cachyos-rc, so a textual prefix match fails even though
        # the running kernel is correct.  Ownership of the running release's
        # vmlinuz is authoritative; keep the prefix match for stable kernels
        # whose module tree may already have been removed by an upgrade.
        if [[ -n $installed ]] &&
           { (( owner_verified )) || [[ $running == "$installed" || $running == "$installed"-* ]]; }; then
            ok "Running kernel $running matches installed package $pkg $installed."
        elif [[ -z $installed ]]; then
            warn "Cannot determine the installed version of $pkg; reboot cannot be ruled out."
            kernel_reboot=1
        else
            warn "Running kernel $running does not match installed package $pkg $installed."
            kernel_reboot=1
        fi
    else
        warn "Running kernel $running is not owned by an installed kernel package."
        kernel_reboot=1
    fi

    info "Installed kernel module trees:"
    local dir owner
    for dir in /usr/lib/modules/*; do
        [[ -d $dir ]] || continue
        owner=$(/usr/bin/pacman -Qoq "$dir/vmlinuz" 2>/dev/null || true)
        printf '  %-42s %s\n' "${dir##*/}" "${owner:-unknown package}"
    done

    if command -v fwupdmgr >/dev/null 2>&1; then
        if timeout 15 fwupdmgr get-devices 2>/dev/null | grep -q 'Needs reboot'; then
            fwupd_reboot=1
            warn "fwupd reports a device with 'Update State: Needs reboot'."
        fi
    fi

    if (( kernel_reboot || fwupd_reboot )); then
        REBOOT_NEEDED=1
        REBOOT_STATUS="recommended"
        warn "Reboot recommended after finishing. No reboot was performed automatically."
    else
        REBOOT_NEEDED=0
        REBOOT_STATUS="not required"
        ok "No reboot required for the running kernel."
    fi
}

refresh_waybar() {
    section "Waybar refresh"
    if (( DRY_RUN )); then
        info "[dry-run] Would signal Waybar to re-run the update checker."
        return
    fi
    local -a pids=()
    mapfile -t pids < <(pgrep -u "$(id -u)" -x waybar 2>/dev/null || true)
    if (( ${#pids[@]} == 0 )); then
        info "Waybar is not running; nothing to refresh."
    elif kill -s RTMIN+8 "${pids[@]}" 2>/dev/null; then
        ok "Waybar update indicator refreshed."
    else
        warn "Could not signal Waybar to refresh."
    fi
}

print_summary() {
    section "Result"
    (( DRY_RUN )) && warn "DRY RUN: no packages, files, services or timers were changed."

    printf '  %-28s %s\n' "Upgrade" "$UPGRADE_STATUS"
    if (( INIT_AVAILABLE )); then
        local start_suffix=""
        (( INIT_FROM_CACHE )) && start_suffix=" (cached)"
        printf '  %-28s %s\n' "Updates at start" \
            "$INIT_TOTAL ($INIT_REPO repository, $INIT_AUR AUR, $INIT_FLATPAK Flatpak)$start_suffix"
    else
        printf '  %-28s %s\n' "Updates at start" "not cached (Paru showed live plan)"
    fi
    printf '  %-28s %s\n' "Updates after" \
        "$FINAL_TOTAL ($FINAL_REPO repository, $FINAL_AUR AUR, $FINAL_FLATPAK Flatpak)"
    printf '  %-28s %s\n' "Orphans" "$ORPHAN_STATUS"
    printf '  %-28s %s\n' "Package cache" "$CACHE_STATUS"
    printf '  %-28s %s\n' "Config files remaining" "$PACNEW_REMAINING"
    printf '  %-28s %s\n' "Services" "$SERVICE_STATUS"
    printf '  %-28s %s\n' "Reboot" "$REBOOT_STATUS"

    if (( ${#FINAL_ERRORS[@]} > 0 )); then
        printf '\n'
        for message in "${FINAL_ERRORS[@]}"; do
            err "$message"
        done
    fi

    if (( REBOOT_NEEDED )); then
        printf '\n%sReboot when convenient to finish kernel or firmware changes.%s\n' "$YELLOW" "$RESET"
    fi
}

main() {
    printf '%s\n' "${BOLD}${BLUE}System update and maintenance${RESET}"
    (( DRY_RUN )) && warn "Dry run: inspection only."

    section "Updater check"
    if ! check_other_updaters; then
        err "Another package transaction is in progress. Wait for it to finish and rerun."
        UPGRADE_STATUS="not started (updater busy)"
        FINAL_REPO=$INIT_REPO
        FINAL_AUR=$INIT_AUR
        FINAL_FLATPAK=$INIT_FLATPAK
        FINAL_TOTAL=$INIT_TOTAL
        FINAL_ERRORS=("Workflow aborted because another updater is running.")
        print_summary
        return 1
    fi
    ok "No other updater is running."

    section "Available updates"
    if (( DRY_RUN )); then
        collect_counts "$WORKDIR/initial"
        INIT_AVAILABLE=1
    elif load_cached_counts; then
        INIT_AVAILABLE=1
        INIT_FROM_CACHE=1
        if (( C_CACHE_AGE > 7200 )); then
            warn "The cached list is $(format_age "$C_CACHE_AGE"); Paru will refresh repositories after authentication."
        fi
    else
        INIT_AVAILABLE=0
        warn "No cached update list is available yet; Paru will show the live upgrade plan after authentication."
    fi
    if (( INIT_AVAILABLE )); then
        INIT_REPO=$C_REPO
        INIT_AUR=$C_AUR
        INIT_FLATPAK=$C_FLATPAK
        INIT_TOTAL=$C_TOTAL
        print_counts
    fi

    section "Arch news"
    info "Paru will show any unread Arch news before the upgrade (NewsOnUpgrade)."
    info "The coloured package plan and Paru's confirmation prompt follow."

    section "Upgrade"
    if (( DRY_RUN )); then
        info "[dry-run] Would run: paru --pacman /usr/local/bin/pacman-filtered -Syu"
        UPGRADE_STATUS="skipped (dry-run)"
    else
        if ! auth_sudo; then
            UPGRADE_STATUS="not started (sudo failed)"
            FINAL_REPO=$INIT_REPO
            FINAL_AUR=$INIT_AUR
            FINAL_FLATPAK=$INIT_FLATPAK
            FINAL_TOTAL=$INIT_TOTAL
            FINAL_ERRORS=("Workflow aborted because sudo authentication failed.")
            print_summary
            return 1
        fi

        paru --pacman /usr/local/bin/pacman-filtered --combinedupgrade --upgrademenu --color always -Syu 2> >(filter_paru_stderr >&2)
        rc=$?
        if (( rc == 0 )); then
            UPGRADE_STATUS="success"
        else
            if (( rc == 130 )); then
                UPGRADE_STATUS="cancelled"
            else
                UPGRADE_STATUS="failed (exit $rc)"
            fi
            FINAL_REPO=$INIT_REPO
            FINAL_AUR=$INIT_AUR
            FINAL_FLATPAK=$INIT_FLATPAK
            FINAL_TOTAL=$INIT_TOTAL
            FINAL_ERRORS=("Upgrade did not complete; maintenance steps were skipped.")
            print_summary
            (( rc == 130 )) && return 130
            return 1
        fi
    fi

    section "Local scenefx-git"
    if (( DRY_RUN )); then
        info "[dry-run] Would run: update-scenefx --install (if present)"
    else
        local scenefx_helper="${UPDATE_ALL_SCENEFX_HELPER-$HOME/.local/bin/update-scenefx}"
        if [[ -n $scenefx_helper && -x $scenefx_helper ]]; then
            if "$scenefx_helper" --install; then
                ok "Local scenefx-git is current."
            else
                warn "Local scenefx-git update failed; run it manually."
                LOCAL_SCENEFX_ERROR="Local scenefx-git update failed."
            fi
        else
            info "Local scenefx-git helper not installed; skipping."
        fi
    fi

    review_orphans
    review_cache
    review_configs
    service_diagnostic
    kernel_check
    refresh_waybar

    section "Post-upgrade update check"
    if (( DRY_RUN )); then
        info "[dry-run] Skipping post-upgrade check; initial counts are shown in the summary."
        FINAL_REPO=$INIT_REPO
        FINAL_AUR=$INIT_AUR
        FINAL_FLATPAK=$INIT_FLATPAK
        FINAL_TOTAL=$INIT_TOTAL
        FINAL_ERRORS=()
        [[ -n $LOCAL_SCENEFX_ERROR ]] && FINAL_ERRORS+=("$LOCAL_SCENEFX_ERROR")
    else
        collect_counts "$WORKDIR/final"
        FINAL_REPO=$C_REPO
        FINAL_AUR=$C_AUR
        FINAL_FLATPAK=$C_FLATPAK
        FINAL_TOTAL=$C_TOTAL
        FINAL_ERRORS=("${C_ERRORS[@]}")
        [[ -n $LOCAL_SCENEFX_ERROR ]] && FINAL_ERRORS+=("$LOCAL_SCENEFX_ERROR")
        for message in "${C_WARNINGS[@]}"; do
            warn "$message"
        done
        if (( FINAL_TOTAL == 0 && ${#FINAL_ERRORS[@]} == 0 )); then
            ok "No repository, AUR or Flatpak updates remain."
        else
            warn "Post-upgrade check still reports $FINAL_TOTAL pending update(s)."
        fi
    fi

    print_summary
    return 0
}

main
exit $?
