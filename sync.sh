#!/usr/bin/env bash
set -euo pipefail
ROOT="${DOTFILES_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)}"
[[ $EUID -ne 0 || ${SYNC_ALLOW_ROOT:-0} == 1 ]] || { echo "Run as your normal user; privileged operations use sudo." >&2; exit 1; }
ROOT="$(cd -- "$ROOT" && pwd)"
command="${1:-check}"
case "$command" in pull) command=collect ;; esac
case "$command" in check|validate|deploy|collect|setup-timers) ;; *) echo "Usage: $0 {check|validate|deploy [--dry-run]|collect|pull|setup-timers}"; exit 1 ;; esac
[[ $# -le 1 || ( $# -eq 2 && $command == deploy && $2 == --dry-run ) ]] || { echo "Unexpected arguments" >&2; exit 1; }
index="$(mktemp)"
trap 'rm -f -- "$index"' EXIT
git -C "$ROOT" ls-files --stage -z -- home/ system/ > "$index"
paths=(); modes=()
while IFS= read -r -d '' entry; do
    mode="${entry%% *}"
    rel="${entry#*$'\t'}"
    [[ $mode == 100644 || $mode == 100755 ]] || { echo "Unsupported Git mode: $rel" >&2; exit 1; }
    [[ $rel != *$'\n'* && $rel != *'/../'* ]] || exit 1
    paths+=("$rel"); modes+=("${mode:3}")
done < "$index"
[[ ${#paths[@]} -gt 0 ]] || { echo "No tracked home/system files found" >&2; exit 1; }
live_path() { case "$1" in home/*) printf '%s/%s' "$HOME" "${1#home/}" ;; system/*) printf '/%s' "${1#system/}" ;; esac; }
host_id() { printf '%s' "${SYNC_HOST:-$(sed -n 's/^ID=//p' /etc/os-release 2>/dev/null | head -n 1)}"; }
check_shell_syntax() {
    local rel="$1" first
    IFS= read -r first < "$ROOT/$rel" || true
    case "$rel" in
        *.zsh)
            zsh -n "$ROOT/$rel"
            return
            ;;
    esac
    case "$first" in
        '#!'*bash*) bash -n "$ROOT/$rel" ;;
        '#!'*'/sh'*|'#!'*'env sh'*) sh -n "$ROOT/$rel" ;;
        '#!'*zsh*) zsh -n "$ROOT/$rel" ;;
    esac
}
validate() {
    local rel entry mode script sway_version
    for rel in "${paths[@]}"; do
        [[ -f "$ROOT/$rel" && ! -L "$ROOT/$rel" ]] || { echo "Missing or symlinked source: $rel" >&2; return 1; }
        check_shell_syntax "$rel"
    done
    while IFS= read -r -d '' entry; do
        mode="${entry%% *}"
        rel="${entry#*$'\t'}"
        [[ $mode == 100644 || $mode == 100755 ]] || { echo "Unsupported Git mode: $rel" >&2; return 1; }
        [[ $rel != *$'\n'* && $rel != *'/../'* ]] || return 1
        [[ -f "$ROOT/$rel" && ! -L "$ROOT/$rel" ]] || { echo "Missing or symlinked source: $rel" >&2; return 1; }
        check_shell_syntax "$rel"
    done < <(git -C "$ROOT" ls-files --stage -z -- ubuntu-thinkpad)
    for script in activity-overview.sh clipboard-history.sh focus-window.sh media-idle-inhibit.sh move-container-workspace.sh; do
        cmp -s "$ROOT/home/.config/sway/scripts/$script" "$ROOT/ubuntu-thinkpad/.config/sway/scripts/$script" || {
            echo "Shared Sway script differs between hosts: $script" >&2
            return 1
        }
    done
    bash -n "$ROOT/sync.sh"
    zsh -n "$ROOT/home/.zshrc"
    zsh -n "$ROOT/ubuntu-thinkpad/.zshrc"
    python3 - "$ROOT" <<'PY'
import ast,json,re,sys
from pathlib import Path
root=Path(sys.argv[1])
def unique(pairs):
    result={}
    for key,value in pairs:
        if key in result: raise ValueError(f"Duplicate JSON key: {key}")
        result[key]=value
    return result
def load_jsonc(path):
    text=path.read_text()
    text=re.sub(r'("(?:\\.|[^"\\])*")|//[^\n]*|/\*.*?\*/',lambda m:m.group(1) or '',text,flags=re.S)
    text=re.sub(r'("(?:\\.|[^"\\])*")|,\s*(?=[}\]])',lambda m:m.group(1) or '',text)
    return json.loads(text,object_pairs_hook=unique)
for rel in ('home/.config/waybar/config.jsonc','ubuntu-thinkpad/.config/waybar/config.jsonc'):
    data=load_jsonc(root/rel)
    refs=[]
    for key in ('modules-left','modules-center','modules-right'):
        refs.extend(data.get(key,[]))
    missing=[name for name in refs if name not in data]
    if missing: raise SystemExit(f"{rel}: unknown modules: {', '.join(missing)}")
    scripts=set(re.findall(r'(?:\$HOME|~)/\.config/waybar/scripts/([A-Za-z0-9._-]+)',json.dumps(data)))
    script_dir=(root/rel).parent/'scripts'
    missing_scripts=[name for name in sorted(scripts) if not (script_dir/name).is_file()]
    if missing_scripts: raise SystemExit(f"{rel}: missing scripts: {', '.join(missing_scripts)}")
for rel in ('home/.config/fastfetch/config.jsonc','ubuntu-thinkpad/.config/fastfetch/config.jsonc'):
    path=root/rel
    if path.exists(): load_jsonc(path)
def check_sway_bindings(rel):
    mode='default'
    seen={}
    for number,line in enumerate((root/rel).read_text().splitlines(),1):
        text=line.strip()
        if not text or text.startswith('#'): continue
        match=re.match(r'mode\s+"([^"]+)"\s*\{',text)
        if match:
            mode=match.group(1)
            continue
        if text == '}':
            mode='default'
            continue
        if not text.startswith('bindsym '): continue
        parts=text.split()
        index=1
        while index < len(parts) and parts[index].startswith('--'):
            index += 1
        if index >= len(parts): continue
        key=parts[index]
        slot=(mode,key)
        if slot in seen:
            raise SystemExit(f"{rel}:{number}: duplicate bindsym {key} in mode {mode} (first at line {seen[slot]})")
        seen[slot]=number
for rel in ('home/.config/sway/config','ubuntu-thinkpad/.config/sway/config'):
    check_sway_bindings(rel)
for base in ('home','system','ubuntu-thinkpad'):
    for path in (root/base).rglob('*.py'):
        data=path.read_text()
        if 'python' in data.split('\n',1)[0]: ast.parse(data,filename=str(path))
PY
    sway_version="$(sway --version 2>&1)"
    if grep -q 'swayfx' <<<"$sway_version"; then
        sway --validate -c "$ROOT/home/.config/sway/config"
    else
        echo "Skipping CachyOS SwayFX config: sway is not SwayFX" >&2
    fi
    sway --validate -c "$ROOT/ubuntu-thinkpad/.config/sway/config"
    if grep -qE '^[[:space:]]*(corner_radius|blur|blur_[a-z_]+|shadow|shadow_[a-z_]+|dim_inactive|default_dim_inactive)\b' "$ROOT/ubuntu-thinkpad/.config/sway/config"; then
        echo "Ubuntu Sway config uses SwayFX-only directives" >&2
        return 1
    fi
    if command -v foot >/dev/null 2>&1; then
        foot --check-config -c "$ROOT/home/.config/foot/foot.ini"
        foot --check-config -c "$ROOT/ubuntu-thinkpad/.config/foot/foot.ini"
    else
        echo "foot not found; skipping foot config validation" >&2
    fi
    echo "Validated ${#paths[@]} tracked CachyOS files and the Ubuntu ThinkPad tree."
}
# Compares the repository against the live files of the host this script runs
# on, so drift (live edited but not collected, or deployed file since changed)
# is visible to whichever agent runs `check` next. Host detection uses
# /etc/os-release ID (override with SYNC_HOST=cachyos|ubuntu). Root-only files
# that cannot be read as the current user are reported as UNVERIFIED, not as
# drift. Also prints the cross-host PENDING items recorded in the Ubuntu
# ledger. Only the check/validate command runs this; deploy is not gated on
# drift, because deploying over drift is sometimes exactly what is intended.
live_drift() {
    local host status=0 pending
    host="$(host_id)"
    case "$host" in
        cachyos|arch) host=cachyos ;;
        ubuntu) host=ubuntu ;;
        *) echo "Live drift check skipped: unknown host ID '${host:-unknown}' (set SYNC_HOST=cachyos|ubuntu to override)." >&2 ;;
    esac
    if [[ $host == cachyos || $host == ubuntu ]]; then
        python3 - "$ROOT" "$host" <<'PY' || status=$?
import hashlib, os, subprocess, sys
from pathlib import Path
root = Path(sys.argv[1]); host = sys.argv[2]; home = Path.home()
def tracked(prefix):
    out = subprocess.check_output(['git', '-C', str(root), 'ls-files', '--stage', '--', prefix], text=True)
    result = []
    for line in out.splitlines():
        if not line:
            continue
        meta, rel = line.split('\t', 1)
        result.append((meta.split()[0], rel))
    return result
pairs = []  # (repo-relative path, live path, git mode)
if host == 'cachyos':
    for mode, rel in tracked('home/'):
        # Live-specific provider list; never collected or deployed (see below).
        if rel == 'home/.config/opencode/opencode.jsonc':
            continue
        pairs.append((rel, home / rel[len('home/'):], mode))
    for mode, rel in tracked('system/'):
        pairs.append((rel, Path('/' + rel[len('system/'):] ), mode))
else:
    for mode, rel in tracked('ubuntu-thinkpad/'):
        rest = rel[len('ubuntu-thinkpad/'):]
        if rest.startswith(('.config/', '.local/')) or rest in ('.zshrc', '.p10k.zsh'):
            pairs.append((rel, home / rest, mode))
        elif rest.startswith('system/'):
            # Repo-only documentation and tests under system/ are not deployed.
            if rest == 'system/README.md' or rest.startswith('system/tests/'):
                continue
            pairs.append((rel, Path('/' + rest[len('system/'):] ), mode))
def digest(data):
    return hashlib.sha256(data).hexdigest()
differs, missing, unverified, mode_differs, ok = [], [], [], [], 0
for rel, live, mode in pairs:
    try:
        repo_bytes = (root / rel).read_bytes()
    except OSError:
        continue
    try:
        live_bytes = live.read_bytes()
    except PermissionError:
        unverified.append(rel)
        continue
    except FileNotFoundError:
        # A missing file under an unsearchable parent (e.g. /root/...) is
        # unverifiable as this user, not proven absent.
        blocked, parent = False, live.parent
        while True:
            try:
                parent.stat()
                break
            except PermissionError:
                blocked = True
                break
            except FileNotFoundError:
                if parent.parent == parent:
                    break
                parent = parent.parent
        (unverified if blocked else missing).append(rel)
        continue
    except OSError:
        unverified.append(rel)
        continue
    if digest(repo_bytes) != digest(live_bytes):
        differs.append(rel)
    else:
        ok += 1
    if (mode == '100755') != bool(os.stat(live).st_mode & 0o111):
        mode_differs.append(rel)
print(f"Live drift check ({host} host, {len(pairs)} deployed files): {ok} match live")
for rel in differs:
    print(f"  DIFFERS {rel}")
for rel in missing:
    print(f"  MISSING-LIVE {rel}")
for rel in mode_differs:
    print(f"  MODE-DIFFERS {rel}")
for rel in unverified:
    print(f"  UNVERIFIED (root-only, needs sudo to compare) {rel}")
sys.exit(1 if differs or missing or mode_differs else 0)
PY
    fi
    pending="$(grep -E '^- PENDING\(' "$ROOT/ubuntu-thinkpad/README.md" || true)"
    if [[ -n $pending ]]; then
        echo "Cross-host PENDING items from the ubuntu-thinkpad/README.md ledger:"
        printf '%s\n' "$pending"
    fi
    if (( status != 0 )); then
        echo "Live drift found. Resolve it first: collect live files into the repo" >&2
        echo "(CachyOS: ./sync.sh collect; Ubuntu: copy live files into the ubuntu-thinkpad/ tree)" >&2
        echo "for files whose live version is intended, or deploy the repo copies where the repo is intended." >&2
        return 1
    fi
    return 0
}
require_fifo() {
    [[ -f /usr/local/bin/snapper-fifo.py ]] || { echo "Existing FIFO script required; no replacement is supplied." >&2; return 1; }
    local key
    for key in NUMBER_CLEANUP TIMELINE_CREATE TIMELINE_CLEANUP EMPTY_PRE_POST_CLEANUP; do
        sudo grep -qE "^${key}=\"no\"$" /etc/snapper/configs/root || { echo "Unexpected Snapper policy: $key must remain no" >&2; return 1; }
    done
}
if [[ $command == check || $command == validate ]]; then validate; live_drift; exit; fi
if [[ $command == setup-timers ]]; then
    [[ $(host_id) != ubuntu ]] || { echo "setup-timers is CachyOS-only; refusing on the Ubuntu host." >&2; exit 1; }
    require_fifo
    sudo grep -qE '^ExecStartPre=/usr/local/bin/snapper-fifo.py --apply --limit 200$' /etc/systemd/system/snapper-cleanup.service.d/zz-fifo.conf
    state="$HOME/.local/state/cachyos-config-backups"
    mkdir -p -- "$state"; chmod 700 "$state"
    record="$(mktemp "$state/timers-before-XXXXXXXX.txt")"
    for unit in snapper-timeline.timer snapper-cleanup.timer paccache.timer 'btrfs-scrub@-.timer'; do
        { printf '%s: ' "$unit"; systemctl is-enabled "$unit" || true; } >> "$record"
    done
    sudo systemctl daemon-reload
    sudo systemctl disable --now snapper-timeline.timer
    sudo systemctl enable --now snapper-cleanup.timer paccache.timer 'btrfs-scrub@-.timer'
    echo "Timer setup complete; previous enablement states: $record"
    echo "No cleanup service or snapshot deletion was explicitly started."
    exit
fi
# deploy/collect write the CachyOS live paths (home/, system/); on the Ubuntu
# host those trees must be copied manually per ubuntu-thinkpad/README.md.
# A dry-run deploy only prints paths, so it stays allowed everywhere.
if [[ $command == collect || ($command == deploy && ${2:-} != --dry-run) ]]; then
    [[ $(host_id) != ubuntu ]] || { echo "Refusing to $command on the Ubuntu host: home/ and system/ are CachyOS live paths. Deploy ubuntu-thinkpad/ files manually per ubuntu-thinkpad/README.md." >&2; exit 1; }
fi
if [[ $command == deploy ]]; then
    validate
    if [[ ${2:-} == --dry-run ]]; then
        for rel in "${paths[@]}"; do printf '%s -> %s\n' "$ROOT/$rel" "$(live_path "$rel")"; done
        echo "Dry run only; no files, timers or settings changed."
        exit
    fi
    sudo -v
    require_fifo
fi
for rel in "${paths[@]}"; do
    target="$(live_path "$rel")"
    [[ $command == deploy ]] || target="$ROOT/$rel"
    [[ ! -L $target ]] || { echo "Refusing to overwrite symlink: $target" >&2; exit 1; }
done
state="$HOME/.local/state/cachyos-config-backups"
mkdir -p -- "$state"; chmod 700 "$state"
backup="$(mktemp -d "$state/$(date +%Y%m%d-%H%M%S)-XXXXXXXX")"
chmod 700 "$backup"
for i in "${!paths[@]}"; do
    rel="${paths[$i]}"; live="$(live_path "$rel")"
    # The live OpenCode file holds the user's provider list; the tracked file is
    # only a minimal stub.  Never collect the live file over the stub, and on
    # deploy keep an existing live file instead of replacing it.
    if [[ $rel == "home/.config/opencode/opencode.jsonc" ]]; then
        if [[ $command == collect || ( $command == deploy && -e $live ) ]]; then
            echo "Skipping live-specific file: $live" >&2
            continue
        fi
    fi
    if [[ $command == deploy ]]; then src="$ROOT/$rel"; dst="$live"; else src="$live"; dst="$ROOT/$rel"; fi
    if [[ $command == collect && ! -f $src ]]; then echo "Skip missing live file: $src"; continue; fi
    saved="$backup/$rel"
    mkdir -p -- "$(dirname -- "$saved")"
    printf '%s\t%s\n' "$rel" "$dst" >> "$backup/manifest.tsv"
    if [[ -e $dst ]]; then
        if [[ $command == deploy && $rel == system/* ]]; then sudo cp -a -- "$dst" "$saved"; else cp -a -- "$dst" "$saved"; fi
    else printf '%s\n' "$dst" >> "$backup/originally-absent.txt"; fi
    if [[ $command == deploy && $rel == system/* ]]; then
        sudo install -D -o root -g root -m "${modes[$i]}" -- "$src" "$dst"
    elif [[ $command == collect && $rel == system/* ]]; then
        mkdir -p -- "$(dirname -- "$dst")"
        temp="$(mktemp "$(dirname -- "$dst")/.collect-XXXXXXXX")"
        # shellcheck disable=SC2024 # $temp is a user-owned mktemp file; sudo only reads the source
        if ! sudo cat -- "$src" > "$temp"; then rm -f -- "$temp"; exit 1; fi
        chmod "${modes[$i]}" "$temp"; mv -- "$temp" "$dst"
    else install -D -m "${modes[$i]}" -- "$src" "$dst"; fi
done
if [[ $command == deploy ]]; then
    sudo systemctl daemon-reload
    echo "Deployment complete. Backup: $backup"
    echo "Reload Sway with Mod+Shift+c; exec startup entries take effect next login."
    echo "Restart Brave normally. Restart PipeWire separately only when convenient."
    echo "Run './sync.sh setup-timers' explicitly to configure maintenance timers."
else
    echo "Collected live files into the repository. Backup: $backup"
    echo "This was not git pull. Review git diff before committing or pushing."
    echo "The existing host FIFO implementation is not replaced or collected automatically."
fi
