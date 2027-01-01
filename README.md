# CachyOS configuration deployment

[![check](https://github.com/Quetzalcoatlus2/CachyOS-Configs/actions/workflows/check.yml/badge.svg)](https://github.com/Quetzalcoatlus2/CachyOS-Configs/actions/workflows/check.yml)

The CachyOS tree is home/ and system/. ubuntu-thinkpad/ stays separate; do not deploy the CachyOS system tree on Ubuntu. Its existing autotiling startup entry is unchanged.

## Commands

Run as the normal desktop user, never sudo the whole script. Use git pull --ff-only to download commits. sync.sh collect (legacy alias: pull) copies live files INTO the repository; it never downloads commits.

```sh
bash sync.sh check
bash sync.sh deploy --dry-run
bash sync.sh deploy
bash sync.sh setup-timers
```

Optionally activate the pre-commit hook once per clone (`git config core.hooksPath .githooks`): it syntax-checks staged shell files by shebang (`bash -n`, `sh -n`, `zsh -n`), compiles staged Python sources, and lints them with ShellCheck (sh/bash) and Pyflakes (Python) when available. Dependabot proposes weekly `actions/checkout` updates.

Only Git-tracked regular files under home/ and system/ are deployed. Untracked files are ignored; review and git add intended configuration files before deploying them. Executable permissions come from the Git index, not a blanket chmod. Validation checks shell and Zsh syntax, Python parsing, JSONC keys, Sway configs and duplicate bindings, foot configs, Waybar module and script references, shared Sway script parity, and the Ubuntu ThinkPad tree. It is not a full runtime test.

Deploy backs up each overwritten file under the printed private state directory and records destination paths in manifest.tsv. originally-absent.txt records newly created destinations. Backups mirror the repository paths. Deployment is not transactional and does not perform automatic rollback; restore the affected backup files to their recorded destinations if necessary. System backups may require sudo to read or restore. collect also backs up repository files before replacing them.

`home/.config/opencode/opencode.jsonc` is deliberately excluded from collect and deploy: the tracked file is a minimal stub, while the live file holds the user's provider list. A new machine gets the stub; an existing live file is left untouched.

`check` also runs a live-drift comparison: it hashes this host's deployed files against the repository, lists any that differ or are missing live (root-only files are reported as UNVERIFIED, not drift), and prints the cross-host PENDING items from the Ubuntu ledger. Drift fails the check; deploy is not gated on it. Use `SYNC_HOST=cachyos|ubuntu` to override host detection from `/etc/os-release`.

Pushes and pull requests are validated by GitHub Actions (`.github/workflows/check.yml`): an Arch container (the configs need Sway >= 1.10 for `bindgesture`) runs `SYNC_HOST=ci bash sync.sh check` — live-drift comparison skipped, as CI has no live host — plus ShellCheck over every tracked sh/bash script (including extensionless scripts), `zsh -n` over every tracked `.zsh`/`.zshrc`, `actionlint` for the workflows, Pyflakes over every tracked Python file and extensionless Python helper, all unit-test modules discovered dynamically from tracked `test_*.py` files rather than hardcoded directories, and a Clang C17 toolchain smoke compile. Repository integrity tests parse all tracked JSON/JSONC/TOML/YAML configs, assert the workflow keeps its quality-gate steps/tools, verify the shared calendar copy and shell aliases, and check required executable bits. The CachyOS Waybar suite runs as an unprivileged user when the container executes as root, matching the real sudo path. Container quirks handled in the workflow: `SYNC_ALLOW_ROOT=1` (steps run as root), a scratch `XDG_RUNTIME_DIR`, and `WLR_BACKENDS=headless` so `sway --validate` works without a seat. The first CI runs failed on each container quirk in turn (root guard, dubious ownership, missing diffutils/python, sway file-cap EPERM fixed via `setcap -r`); the workflow now passes end-to-end. The workflow uses least-privilege `contents: read`, a 20-minute job timeout, `bash` as the explicit default run shell (container jobs otherwise default to `sh`, which would break `mapfile`/process-substitution steps), and the existing concurrency cancellation.

## Agent coordination (CachyOS <-> Ubuntu ThinkPad)

Agents run on both hosts and hand work to each other through the ledger at the top of `ubuntu-thinkpad/README.md`. No side channel is assumed; the repository is the whole conversation.

1. On every pull, the pulling agent runs `bash sync.sh check` first: it validates both trees, reports live drift for its own host, and prints every open `- PENDING(host):` ledger bullet. Drift is resolved before anything else (collect live into the repo when the live version is intended, deploy the repo copy when it is).
2. On every push, the pushing agent classifies its own diff (`git show --stat`) per file path: `home/` and `system/` are CachyOS-only, `ubuntu-thinkpad/` files are Ubuntu-applicable, `sync.sh` and the READMEs apply to both. It adds a ledger bullet recording, for each relevant change, what the other host must do — deployed, deferred, intentionally skipped, or no impact — and updates the "Last full sync" bullet.
3. Any action a host still owes is one ledger bullet starting `- PENDING(host):` containing the exact command(s) and the date added. When the owning agent completes it, it deletes the bullet and adds a normal completion bullet with the result (hashes, test outcomes). Nothing is silently skipped; if an item cannot be done, its bullet is rewritten to say why.
4. A host that another agent cannot reach (ThinkPad offline, no sudo) is recorded as a PENDING bullet with the commands to run once access exists, never as assumed done.

## Snapshots and maintenance

The existing /usr/local/bin/snapper-fifo.py implementation is preserved and required. The cleanup-service drop-in runs the FIFO cleanup as ExecStartPre with --limit 200, clears the vendor ExecStart so snapper's own number cleanup does not run, and keeps the vendor ExecStartPre/ExecStopPost hooks, including Limine's lock. The current implementation is tracked at system/usr/local/bin/snapper-fifo.py; review it before deploying to a fresh machine. No alternate deletion algorithm is introduced.

The system tree also tracks the host-specific boot and maintenance inputs: /etc/fstab, /etc/mkinitcpio.conf, /etc/default/limine, /etc/pacman.conf, /etc/snapper/configs/root, the keyboard/locale/hostname settings, the weekly snapshot timer, and the local update/snapshot helpers. Review and adjust these before deploying to a different machine. Deploy installs the files but does not rebuild the initramfs, regenerate locales, or rewrite the kernel command line.

NUMBER_CLEANUP, TIMELINE_CREATE, TIMELINE_CLEANUP and EMPTY_PRE_POST_CLEANUP must remain no in /etc/snapper/configs/root. Deploy refuses unexpected policy values. NUMBER_LIMIT and NUMBER_LIMIT_IMPORTANT are inactive while number cleanup is disabled; the operative cap is the FIFO command's --limit 200. Existing script rules, including any protection exceptions, remain unchanged.

Deploy reloads systemd but does not explicitly start snapshot cleanup, restart zram, apply sysctls, restart applications or change the kernel. The next scheduled cleanup uses the new limit and may delete snapshots exceeding it. setup-timers separately records prior enablement states, disables the unused timeline timer and enables cleanup, paccache and root Btrfs scrub timers. Starting timers can trigger overdue maintenance jobs.

Paccache keeps three versions per package while protecting files modified within 30 days. This is not a fixed disk-space cap or deletion of everything older than 30 days.

`cachyos-rate-mirrors.service` retries a failed run after 30 seconds, up to ten attempts in ten minutes. Its timer can fire immediately after resume, when NetworkManager reports the link online before DNS resolution is ready; previously that transient failure left the mirror lists unchanged until the next ten-day timer elapse.

The weekly snapshot service now fails when `snapper` cannot create the snapshot; previously the unit still reported success and an empty backup looked healthy. The NVMe scheduler rule writes only to whole block devices, so the controller and partitions no longer produce udev errors at boot. The IdeaPad power-profile service is `Type=exec`, so its `multi-user.target` start job finishes as soon as the script is executed; the script then waits for the D-Bus-activated `power-profiles-daemon.service` (which is ordered after `multi-user.target`) and applies the profile. With `Type=oneshot`, boot waited ~25 seconds for `powerprofilesctl` while PPD's activation waited for `multi-user.target`, delaying the graphical target until the D-Bus timeout. The unit no longer orders itself after PPD, which had formed an ordering cycle and could leave PPD unactivated.

## Desktop activation

Autotiling is loaded through the existing include /etc/sway/config.d/* using system/etc/sway/config.d/99-autotiling.conf. exec avoids duplicate helpers on config reload. For this session, start it only if absent:

```sh
swaymsg reload
pgrep -u "$(id -u)" -x autotiling >/dev/null || swaymsg exec autotiling
```

Restart Waybar or log out and back in to load its restored CPU sensor. The sensor path is verified for the Ryzen laptop, not universal across different hardware. Exit Brave normally and reopen it to load the restored feature list. Other Brave workarounds and the 12 GiB zram configuration are unchanged.

Idle locking and display power-off use `swayidle` with `swaylock-effects`; the
Sway config starts `swayidle` at login, locks after one hour of inactivity and
turns displays off five minutes later. `~/.config/sway/scripts/media-idle-inhibit.sh`
holds a logind idle inhibitor while MPRIS media is playing or another uncorked
audio stream is active, so YouTube and music playback never trigger the lock or
display timeout. Streams owned by paused MPRIS players are ignored, so a paused
video does not keep the session awake. Browser fullscreen alone does not inhibit
idle; actual playback is detected by the media daemon (and Chromium's own idle
inhibitor while playing). Install `swayidle` if it is missing; the
inhibitor relies on its systemd support. Playback detection uses `playerctl`
for MPRIS and `pactl` for other audio streams. The MPRIS parser reads the
status from the right, so a player name containing spaces cannot be mistaken
for the status.

`focus-window.sh` (Alt+Tab) reads one Sway tree snapshot for the window list,
the focused window and the pointer target, so a window closing mid-scan cannot
leave the cycle at the wrong index.

## Waybar tooltips

Waybar 0.16.0 is built locally with
`ubuntu-thinkpad/patches/waybar-hover-tooltips.patch.gz` and installed as
`/usr/local/bin/waybar`. That path precedes `/usr/bin` in the session PATH, so
Sway starts the patched binary. The patch keeps the tooltip visible while the
pointer moves into it and uses a layer-shell overlay with no gap under the bar;
`home/.config/waybar/style.css` styles its `waybar-tooltip` class. Clicking the
tooltip, or the module that owns it, dismisses the tooltip until the pointer
leaves and re-enters the module. A workspace or output focus change dismisses
it even when the pointer stays over the old bar, and a periodic check catches
an owner that moves or disappears without a pointer leave event.

A tooltip opens only after the pointer has stayed over its module for the
top-level `tooltip-delay` in milliseconds (`800` here). Passing over the bar on
the way to a window below it therefore no longer flashes a tooltip; hovering
longer than the delay still opens it normally.

The build needs the Waybar headers, `meson`, `ninja` and `gdbus-codegen`
(`glib2-devel`). From a Waybar 0.16.0 source tree:

```sh
gzip -dc /path/to/CachyOS-Configs/ubuntu-thinkpad/patches/waybar-hover-tooltips.patch.gz | patch -p1
meson setup build --prefix=/usr --buildtype=release --auto-features=enabled \
    --wrap-mode=nodownload -Dcpp_std=c++20 -Dexperimental=true \
    -Dcava=disabled -Dtests=disabled -Dman-pages=disabled
meson compile -C build
sudo install -Dm755 build/waybar /usr/local/bin/waybar
swaymsg reload
```

A Waybar package update does not replace `/usr/local/bin/waybar`; rebuild the
patched binary after updating Waybar.

## Background polling

The long-running helpers are sized for a full session, not a benchmark:

- `custom/calendar` is one continuous Python process. It prints the seconds
  label every second but rebuilds the calendar grid and world clock only when
  the minute changes. Keep `interval` off this module; without it Waybar treats
  the script as continuous and `restart-interval` restarts it after a crash.
- `custom/audio-output` is a continuous emitter (no `interval`;
  `restart-interval: 5`). It prints the current sink once, then follows
  `pactl subscribe` sink/card/server events and re-emits only when the
  description or active port changes, with a 30-second safety refresh and a
  polling fallback if subscribe is unavailable. It uses `pactl -f json` with a
  text fallback so older `pactl` versions still work. Steady-state CPU measured
  0.00% over 10 s, versus ~1% of one core when the script (and its two pactl
  plus two jq calls) was respawned every 5 seconds.
- `custom/notifications` is a continuous emitter (no `interval`;
  `restart-interval: 5`). It prints the notification count once, then follows
  mako's D-Bus traffic (new notifications, dismissals, timeouts, restores,
  and makoctl control calls) and re-emits only when the count changes, with a
  30-second safety refresh and a 5-second polling fallback if `dbus-monitor`
  is unavailable or dies. Its own `makoctl list` refresh (`ListNotifications`)
  is ignored so it cannot retrigger itself. This replaces a 5-second exec
  poll costing ~31 ms per run (15.8 ms `makoctl` + 14.1 ms `jq`) ≈ 0.6% of
  one core.
- `media-idle-inhibit.sh` is event-driven: `dbus-monitor` watches MPRIS
  Player property changes and player name-owner changes, while
  `pactl subscribe` watches sinks, sink-inputs, cards and server state. The
  D-Bus stream is compressed first to one `member=...` token per matching
  signal (`grep --line-buffered -oE`), because bash reads a FIFO one byte per
  syscall and a chatty player otherwise dominates the helper's cost:
  Chromium emits bursts of MPRIS property changes, playerctld re-emits every
  one, and `dbus-monitor` prints a ~300-660 byte multi-line block per signal.
  Both watchers feed one per-user FIFO; bursts are coalesced into a single
  refresh, with a 60-second safety refresh and a 5-second polling fallback if
  a watcher is missing or dies. Each external call remains under a 3-second
  `timeout`, so a stalled D-Bus/PipeWire cannot wedge the loop. One
  `playerctl` call returns every player's status, and a Playing player
  returns before PipeWire is queried. The sink check and the MPRIS exclusion
  are unchanged. Idle cost is 0.00% (verified frozen with playback paused);
  during a live playback session the first event-driven revision averaged
  ~1.7% of one core (2.17 MB of event text over 40 minutes), and the
  compressed stream cuts that roughly tenfold: a measured burst of 100
  signals cost ~1.1 ms of CPU per event including the coalesced refreshes
  (~2,700 one-byte token reads instead of ~66,000).
- `custom/network` is also a continuous emitter (no `interval`): one bash
  process prints a JSON line per second and exits when Waybar goes away,
  instead of respawning the script 60 times a minute. It waits with a bash
  self-pipe `read -t` instead of forking `sleep` every second; its rate
  formatter uses `printf -v` to avoid two command-substitution forks per
  second. Refresh-only metadata parsing is pure Bash, derives the Wi-Fi channel
  from `iw link`'s frequency (falling back to `iw dev ... info` only when
  needed), reads wired link speed without `cat`, and caches the JSON-escaped
  SSID until it changes. Isolated 20-second runs fell from 0.65% to 0.33% of
  one core including startup and exit. CPU/memory/temperature poll at 2
  seconds, disk at 30, battery at 10, and the update check at 1 hour. The
  ThinkPad `custom/netspeed` helper is now a bash continuous emitter at 1
  second with the same self-pipe wait, `printf -v` human formatter, pure-Bash
  default-route/`iw` parsing, cached `iw` lookup and channel derivation from
  `iw link` frequency (with `iw info` fallback only when needed). Isolated
  20-second runs on CachyOS fell from 1.78% (old `/bin/sh` version) to 0.34%
  of one core including startup and exit. The ThinkPad now uses Waybar's
  built-in `memory`/`disk` modules like CachyOS instead of the old `memory.sh`/
  `disk.sh` scripts, removing the 2-second `sh`+`awk` spawn and the 30-second
  `df` pair.

On the Ryzen host these changes, together with the event-driven notifications
module and static warning colors below, brought the Waybar process tree from
about 20% to about 1.1% of one CPU core in a 20-second idle sample, while
`media-idle-inhibit.sh` now wakes only on playback/stream events (0.00%
steady-state CPU in a 20-second sample after its startup refresh). The bar's
own redraw remains the largest part; the seconds clock is deliberate. Restart
Waybar (Super+Shift+W) after changing the calendar script, because a Sway
config reload does not restart it.

## Networking

The CachyOS tree ships `system/etc/NetworkManager/dispatcher.d/99-wifi-noscan.sh`. On a weak 5 GHz link NetworkManager's default `bgscan` (`simple:30:-70:86400`) scans every 30 s; each scan takes the radio off-channel long enough to underrun video buffers. The dispatcher clears wpa_supplicant's `bgscan` after association and reassociates once. It does not change channels or power save, and normal scans still run while disconnected or when NetworkManager explicitly requests one.

The Waybar network module shows the active SSID (from `iw`, with an `nmcli` active-SSID fallback), access point, band, channel, signal level and link rate in its tooltip; the bar text keeps the SSID, signal percentage and live throughput. Fixed-width padding and worst-case `min-length` stabilization were tried on 2026-12-10 and reverted the same day at the user's request: the compact original layout (network `min-length`/`max-length: 47`, unpadded rates) is preferred over width stability, even though the 47-char cap can truncate the upload rate at 100% signal with large rates.

`systemd-resolved` LLMNR is disabled by the tracked drop-in `system/etc/systemd/resolved.conf.d/llmnr-no.conf`: LLMNR is spoofable on untrusted LANs and UFW blocks its replies anyway, while mDNS (`.local`) stays enabled. On CachyOS it was installed 2026-12-10 via polkit (`resolvectl llmnr` now reports no); the Ubuntu copy is a ledger PENDING item for that host's agent.

DNS uses opportunistic DNS-over-TLS (`system/etc/systemd/resolved.conf.d/dns-over-tls.conf`): queries to 1.1.1.1/9.9.9.9 are encrypted when port 853 is reachable (verified ESTAB to 1.1.1.1:853) and fall back to plaintext on networks that block it, e.g. captive portals. DNSSEC stays at the distro default (allow-downgrade): the home router intercepts DNS and breaks validation (`DNSSEC=no/unsupported` per link), so forcing it would break resolution. To revert either host: remove the drop-in and restart `systemd-resolved`.

## Terminal and editor shortcuts

Foot maps Ctrl+C to NUL, which is the shell's set-mark key and Micro's copy key,
passes Ctrl+A through, and handles Ctrl+V as paste. In Micro, including
`sudo micro`, Ctrl+C copies the selection (or the current line when nothing is
selected), Ctrl+V pastes, and Ctrl+A selects all. Ctrl+Shift+C is the SIGINT
key. F1 and F2 jump to the start and end of the buffer, matching Foot's
scrollback bindings; Ctrl+S saves. Mouse selections in a shell copy
automatically because `selection-target=both` is set; Ctrl+Insert is the
explicit terminal copy fallback, and Ctrl+V or Ctrl+Shift+V pastes.

Micro uses the terminal clipboard (OSC 52) so copying works through `sudo`
without exposing the user's clipboard socket to the root process. The tracked
`system/root/.config/micro` files give `sudo micro` the same clipboard mode,
bindings and colorscheme; `sync.sh deploy` installs them root-owned.

## Audit notes (2026-12-10)

A full both-hosts audit (live metrics, journal, scripts, tests, parity) found
no failed units, no coredumps, no orphan packages, and all tracked tests
passing (16 battery-sleep + 9 update tests). Boot is firmware/initrd-bound
(userspace graphical target in 5.4 s) and the top-blame services are the
background mirror/keyring refreshes, so no boot change is pending.
(Superseded 2026-12-30: the next boot showed a ~25 s IdeaPad power-profile
deadlock; see the 2026-12-30 boot-ordering note at the end of this file.)

Safe cleanups were done on 2026-12-10 with the user's approval: the paru
clone cache (19 GB of AUR build trees) and Shelly's firefox-nightly download
cache (4.8 GB) were deleted and the four stale `update-all.sh.bak.*`/
`before-*` copies removed from repo tree and live, taking free space from
49 GB to 68 GB. The pacman package cache (2.9 GB) was already within the
paccache retention policy (no candidates), Brave's cache (1.8 GB) is left to
the browser's own clearing, and the three downloaded videos in `~/Downloads`
(118 GB) are user data and were not touched.

Memory footprint, measured 2026-12-10: all persistent custom processes
together were only ~95 MB PSS (Waybar 45 MB, calendar 12 MB, autotiling 6 MB,
mako 2 MB, media daemon and watchers ~1 MB). Continuous emitters replaced the
repeated audio-output and network-traffic process spawns; subsequent audio and
notification emitters each measured 0.00% idle CPU. The notification poll was
replaced by D-Bus events on 2026-12-20 and the media-idle poll by
D-Bus/PipeWire events on 2026-12-29; `media-idle-inhibit.sh` refreshes only on
playback/stream changes with a 60-second safety refresh and 5-second fallback,
and external calls remain bounded by `timeout`. The calendar stays a
single continuous process (~14 MB RSS); `python3 -S`/arena tuning measured
under 0.2 MB and was not applied. The `backup` branch holds
automated snapshots of selected live configs (last snapshot 2026-12-08) and
is reference-only, never merged into `main`. The io-scheduler udev warnings
seen at the 2026-12-04 boot predate the TEST-guarded rule deployed on
2026-12-06 (`adios` confirmed on the whole NVMe device); the next boot
should be warning-free. Also noted 2026-12-10: the tracked sysctl originally set
`vm.swappiness = 180` but the effective runtime value was 150. On 2026-12-30
the setter was found: `/usr/lib/udev/rules.d/30-zram.rules` applies
`SYSCTL{vm.swappiness}=150` when `zram0` reaches `initstate=1`, after
`systemd-sysctl.service` has run. As of 2026-12-31 the live root file
(`/etc/sysctl.d/99-cachyos-laptop.conf`, backed up as
`.../99-cachyos-laptop.conf.before-swappiness150`) and the tracked copy
`system/etc/sysctl.d/99-cachyos-laptop.conf` both set 150; `sysctl vm.swappiness`
reports 150. The zram rule remains in place for the compression path. Two kernels are
installed (`linux-cachyos-rc`, the intended default per the user, and
`linux-cachyos-bore-lto`; a later boot on 2026-12-23 selected `bore-lto` —
see the 2026-12-25 live re-check at the end). Whole-system checks on 2026-12-11:
`pacman -Qk` reports zero missing files (only unreadable-by-user paths);
VAAPI hardware decode verified for H.264/HEVC/VP9 on the Raven GPU (VP8/AV1
have no hardware path on this APU and fall back to CPU); interactive zsh
takes ~1.3 s to full init (`cachyos-config.zsh` ~0.7 s, fastfetch ~0.4 s)
but the prompt is instant via Powerlevel10k's cached instant prompt; the
`bind` package stays because it provides `dig` (its DNS server unit is
disabled and unused). Recurring amdgpu register-write timeouts (reg
28b4/1a6f4, ~40/day clustered around wlan reconnects) appear to be PCIe
power-management chatter between GPU and Wi-Fi; no hangs or display errors
accompany them and the journal cap bounds their cost, so ASPM is left
enabled rather than disabling it blindly.
The `ly` login manager runs its stock example config (verified identical to
the packaged example), so it is intentionally untracked. A journald size cap
(`system/etc/systemd/journald.conf.d/50-size-cap.conf`, 256M/64M) is tracked
on both hosts; on CachyOS both it and the LLMNR drop-in were installed
2026-12-10 via polkit and verified, and the root Micro files plus Snapper
config were hash-verified identical to the repo by the same route (the
drift check still lists them UNVERIFIED when run unprivileged). The Ubuntu
copies remain ledger PENDING items. `/boot/limine.conf` is auto-generated by
limine-entry-tool/limine-snapper-sync (200 snapshot entries, rewritten on
every transaction) and is intentionally untracked; its durable settings are
`default_entry: 2`, `remember_last_entry: yes`, `timeout: 5` (entry 2 is
`linux-cachyos-rc`: Limine indexes are 1-based and count the `/+CachyOS`
directory entry, verified against `/usr/share/doc/limine/CONFIG.md`), the CachyOS
Limine theme, and the shared kernel cmdline (`rcu_nocbs=all
rcutree.enable_rcu_lazy=1 quiet nowatchdog splash rw rootflags=subvol=/@`
plus the LUKS/resume UUIDs). `update-all.sh --dry-run` smoke-tested
clean end-to-end on 2026-12-10 (369 lines of checks, 0 updates pending, no
reboot required); fwupd reports no firmware updates either. Suspend and
hibernate were live-tested on 2026-12-10 with RTC wakes: deep suspend and
logind suspend (including the before-sleep swaylock) work; one logind
attempt failed only because the agent's OpenChamber process was in
uninterruptible page-fault I/O and blocked the cgroup freezer. Hibernate
image creation currently fails with ENOMEM under heavy memory pressure
(needed 1,041,413 pages vs 1,008,134 available — Brave plus the agent apps),
while the swapfile (12G) and resume offset are verified correct, so
hibernate should be retested from a clean session; lid-close
suspend-then-hibernate under similar load will wake back instead of
hibernating.

Update incident 2026-12-20: `update-all` failed resolving `libdisplay-info
0.4.0` because `wlroots0.19` required `libdisplay-info.so=3-64`, pulled in
only through stale metadata on the locally built AUR `scenefx-git` package
(installed r349.40c7188-1 declared `libwlroots-0.19.so` / `libscenefx-0.4.so`
while the built `libscenefx-0.5.so` actually links `libwlroots-0.20.so` and
nothing on the system used 0.19). Repacked the same binaries with corrected
`.PKGINFO` (`libwlroots-0.20.so`, provides `libscenefx-0.5.so=…-64`,
pkgrel 2), installed it via polkit, removed orphaned `wlroots0.19`, then ran
the pending 57-package repo upgrade (`systemd 262.3-1`, `zsh 5.9.3`, `foot
1.29`, `shellcheck 0.12.0-6`, etc.), `paccache -r` (168 old packages, 1.04
GiB reclaimed), zero orphans, no `.pacnew`, no failed units. That first
`pkexec pacman -Syu` bypassed the `/usr/local/bin/pacman` (`pacman-filtered`)
wrapper because pkexec's PATH lacks `/usr/local/bin`, leaving the wrapper's
5 explicit newest-across-repos targets pending (which `checkupdates` does not
show). Re-ran the wrapper explicitly (`pkexec /usr/local/bin/pacman -Syu`):
`krb5 1.22.5-1` and `pam 1.7.4-1` (core-testing), `llvm-libs 23.1.7-4`
(extra-testing), `libdisplay-info 0.4.0-1` and `wlroots0.20 0.20.3-2`
(promoted to extra). Because `swayfx-git` linked `libdisplay-info.so.3`, it
was rebuilt against the new libs to upstream HEAD `r7167.4bc2e5f8-1` (0.6.2)
with temporary makedepends (`meson`/`ninja`/`scdoc`, removed afterwards);
`ldd` shows `libdisplay-info.so.4` / `libwlroots-0.20.so`, `sync.sh check`
validates the config, and wrapper-target analysis, `checkupdates` and
`paru -Qua` all report 0. When applying upgrades via polkit, invoke
`/usr/local/bin/pacman` explicitly so the wrapper runs. The user's next
`update-all` run installed both AUR nightly binaries (`firefox-nightly-bin
164.0a1.20261219.213407-1`, `visual-studio-code-insiders-bin 1797639372-1`);
`checkupdates` and `paru -Qua` now report zero pending. The regrown 964 MB
paru clone cache was cleared after confirming paru/makepkg idle. Reboot is
needed to boot `linux-cachyos-rc 7.4.rc7-1` and restore its `/usr/lib/modules`
tree (the running `7.4.0-rc5-2-cachyos-rc` lost its module directory in the
upgrade); systemd PID 1 already reports `262.3-1-arch`. The stale AUR
`scenefx-git` PKGBUILD still declares wlroots 0.19/0.4, so a future explicit
Shelly/paru rebuild of `scenefx-git` would reintroduce the conflict unless
switched to the repo `swayfx`/`scenefx` packages or the AUR PKGBUILD is
fixed. The user decided on 2026-12-30 to keep both git packages at upstream
HEAD and maintain a corrected local `~/build/scenefx-git/PKGBUILD`; see the
secure-boot/compositor ledger note at the end of this file.

`home/.local/bin/update-scenefx` now automates that manual git-package
maintenance: it compares upstream `scenefx` HEAD with the installed commit,
rebuilds the corrected local package with `makepkg`, detects SONAME changes,
updates the local `provides` and repackages, and rebuilds `swayfx-git` via
paru when needed. Both `update-all.sh` and the CachyOS zsh `update` function
invoke it after a successful upgrade; `update-scenefx --check` reports pending
upstream commits without changing anything.

Fresh pass 2026-12-15: no failed units (system or user), no coredumps, no
orphan packages, zero live drift; overnight journal is only the known
amdgpu reg-write noise plus one graceful USB-audio disconnect. `pacman -Qk`
non-clean entries remain unreadable-by-user paths only (amd-ucode image,
bind zones, the 0700 rpcuser nfs statd directory). The paru clone cache had
regrown to 979 MB and was cleared after verifying paru/makepkg were not
running; `paccache` shows 47 retention candidates (710 MiB) that the weekly
`paccache.timer` owns (last run 2026-12-14), and Brave's cache stays left to
the browser. Battery wear measured 20.43 Wh / 35 Wh design (58%) — recorded
as an optional PENDING in the Ubuntu ledger (replace only if runtime is now
insufficient). Preserved invariants re-verified live: swayidle 3600/3900
with before-sleep lock, media-idle inhibitor holding `idle`, resume offset
3337964 on the cmdline with a 12G swapfile, DNSOverTLS=opportunistic with
LLMNR off, BBR/fq active, VAAPI profiles present, journal at 61 MB under
the 256M cap. The untracked `~/.config/paru/paru.conf.bak` (2026-10-24, an
older copy missing the `Devel`/`UpgradeMenu` lines) was left alone as a
user file, not a cache.

Fresh pass 2026-12-20: after completing the wrapper-target upgrades and
rebuilding `swayfx-git`, the system is clean — zero wrapper targets,
`checkupdates` and `paru -Qua`, zero orphans, no `.pacnew`/`.pacsave`, no
failed system/user units, no coredumps, and no new journal errors. The live
compositor stack was re-verified (`swaymsg` responds, `ldd` resolves
`libdisplay-info.so.4` / `libwlroots-0.20.so`, Waybar `bar-0`, swayidle
3600/3900, PipeWire sink, dotfiles-backup timer); `sync.sh check` exits 0
with 121/125 live matches and 4 root-only files UNVERIFIED by design.
Timers are healthy (`paccache`/`fstrim` Mon 00:00, `btrfs-scrub`
2027-01-02). The only outstanding items are the recorded PENDINGs: reboot
to boot `linux-cachyos-rc 7.4.rc7-1` and restore its module tree, Ubuntu
deployments on the ThinkPad, and the optional battery/TPM reboot-verification decisions.

Performance/parity pass 2026-12-20 (second): `custom/audio-output` was
converted from a 5-second exec poll (two `pactl` + two `jq` per run, about
0.05 s CPU every 5 s ≈ 1% of one core) to a continuous `pactl subscribe`
emitter with a 30-second safety refresh, polling fallback, deduplication, and
unchanged JSON/text output; steady-state CPU measured 0.00% over 10 s on
CachyOS. Ubuntu's `custom/memory` and `custom/disk` scripts were replaced by
Waybar's built-in `memory` and `disk` modules with the same format, states
and tooltips as CachyOS, deleting `memory.sh`/`disk.sh` and renaming the CSS
warning/critical selectors. CachyOS live files were deployed with a backup
under `~/.local/state/cachyos-config-backups/` and Waybar reloaded in place
(`pkill -USR2 -x waybar`, single process; bar screenshot verified unchanged
compact layout). A follow-up measurement in the same pass found Waybar using
~10% of one core because infinite CSS pulse animations force a full bar
redraw every frame; `#memory.warning` was active at 81-86% memory, and
`#battery.full`/warning, CPU, disk and temperature warnings would pulse for
long stretches too. Warning-level states now use their solid warning color
instead (critical, danger, pending-updates and notification pulses are
unchanged), unused `pulse-warning`/`pulse-full` keyframes and Ubuntu's dead
`blink` animation were removed, and live Waybar CPU dropped from ~10.0% to
~1.45% of one core in a 20 s sample with the layout and orange memory
warning unchanged. A further check found the notifications poll was the next
largest helper cost: `makoctl list` (~15.8 ms) plus `jq` (~14.1 ms) every 5 s
is ~31 ms per run ≈ 0.6% of one core. `custom/notifications` is now a
continuous emitter (`notifications.sh`, no `interval`, `restart-interval: 5`)
following mako's D-Bus traffic (`Notify`/`NotificationClosed`/`ActionInvoked`
and `fr.emersion.Mako` control calls, ignoring its own `ListNotifications`),
coalescing bursts, re-emitting only on count changes, refreshing every 30 s,
and falling back to 5-second polling if `dbus-monitor` fails. Output is
byte-identical; notify, dismiss, restore, expiry, fallback, parent-exit and
TERM cleanup tests passed, and the live Waybar tree (bar plus emitters and
monitors) measured ~1.1% of one core over 20 s. A final CachyOS-only
`custom/network` pass removed two per-second rate-formatting subshells and two
refresh-only `awk` parses; isolated CPU fell from 0.52% to 0.37% of one core
in a 60-second comparison, with output/parser parity verified and the live
script redeployed. Ubuntu deployment is recorded as a PENDING bullet;
shellcheck, pyflakes and both unit-test suites pass.

Video playback / memory note 2026-12-24: windowed YouTube VOD playback was
choppy while YouTube's own fullscreen was smooth, and RAM was high with gigabytes
in zram. The long-running Brave instance (started 2026-12-04, with its installed
binary replaced 2026-12-17) had a GPU process in `--use-gl=disabled` fallback
after three crashes, with `--disable-gpu-vsync` passed by the root-owned
`/usr/local/bin/brave-browser-nightly` wrapper (tracked at
`system/usr/local/bin/brave-browser-nightly`); a single renderer consumed
~2.1 GiB PSS and ~106% of one core during playback. Removed only
`--disable-gpu-vsync` from that wrapper (backup under
`~/.local/state/cachyos-config-backups/20261224-175648-pWnj5xNa/`), closed the
Brave windows via `swaymsg ... kill` and relaunched with
`brave-browser-nightly --restore-last-session`. The new GPU process reports
`--gpu-recent-crash-count=0` with no GL-disabled fallback; system available RAM
rose from ~1.7 GiB to ~3.5 GiB, zram from 721 MiB to 282 MiB, and Brave's total
PSS fell from ~3.1 GiB to ~2.0 GiB. The wrapper's cookie-key pinning and other
flags are unchanged.

Component modernization 2026-12-25: following the r/linux thread
["What are some lesser known linux operating system components which have newer, better options?"](https://www.reddit.com/r/linux/comments/1ysu169/what_are_some_lesser_known_linux_operating_system/),
three switches were made on CachyOS using `run0` (polkit-native elevation,
replacing `sudo` for administrative commands on systemd 263; `sudo` remains for
script compatibility and Ubuntu parity):
1. `systemd-timesyncd` → `chrony` (`system/etc/chrony.conf`): two
   NTS-authenticated sources (`time.cloudflare.com`, `ptbtime1.ptb.de`)
   plus an unauthenticated `2.arch.pool.ntp.org` pool fallback for
   networks that block the NTS key exchange, with `minsources 1` — chrony
   still runs its full falseticker/cluster tests across all sources, and
   timesyncd has nothing comparable to NTS authentication. Verified live:
   `run0 chronyc -N authdata` shows the NTS sessions (plain
   `chronyc authdata` over UDP answers "501 Not authorised" — query
   through the Unix socket under run0), `^*` selection of
   `ptbtime1.ptb.de`, and `chronyc tracking` / `timedatectl` report
   synchronized.
2. Built-in Linux VT/getty → `kmscon` (`system/etc/kmscon/kmscon.conf`,
   10,000-line scrollback, DejaVu Sans Mono Unicode font;
   `kmsconvt@tty1.service` active with `OnFailure=getty@tty1.service`,
   `autovt@.service` repointed, `ly@tty2.service` untouched).
3. `sudo` → `run0` for interactive/admin work (no setuid binary). The
   `mirror`, `fixpacman` and `cleanup` zsh aliases were switched to `run0`
   as well (CachyOS `.zshrc` only; Ubuntu's systemd 249 has no `run0`).

Already-modern components verified against the thread: Limine bootloader,
nftables-backed `iptables`, `dbus-broker` on both buses, systemd timers (no
cron), `zlib-ng-compat`, PipeWire, snapper. User tools in use: micro
  (`EDITOR`), btop, eza (aliased over `ls`), bat (`MANPAGER`), ss; ripgrep,
  fd and duf are installed but not aliased over grep/find/du.
`iwd`, `doas`/`sudo-rs`, `systemd-homed`, and init-system alternatives were
deliberately kept; the full per-component ledger and Ubuntu PENDING items are
in `ubuntu-thinkpad/README.md` under "Component modernization ledger".

OpenChamber/OpenCode `muse-ember-1.1-free` error 2026-12-25: requests to
`muse-ember-1.1-free` failed with `` `name` must be at most 128 characters,
got 250 `` (HTTP 400 `invalid_request_error`, `param: name`). Root cause was
a malformed historical tool call, not the model or the goal objective. On
2026-12-24 18:49 UTC `opencode/hy4-flash-free` (high variant) emitted a
250-character bash script as the tool name (ending in
`</arg_value:6124c78e>`; part `chatcmpl-tool-9914c6597ddc3e61`, message
`msg_2a96298f8001cYHcFMNjxqBOpS`, seq 51153). OpenCode recorded the failed
call ("No tool named ... is currently available") but kept it in history, and
the Responses adapter replayed it as a `function_call` item. A captured fork
request had exactly one over-limit name field — `input[293].name`, length 250
— and OpenCode logged `Invalid 'input[293].name': ... maximum length 128 ...
got ... 250`. Muse's gateway rejects historical `function_call.name` longer
than 128 characters, while the other models tolerated the bad history. The
257-character goal objective was initially suspected and shortened to 104
characters, but shortening had no effect and was wrong; the original wording
is restored. Later compactions dropped the bad item from active context
(latest keepID seq 54268 > 51153) and a fresh-session Muse request had already
succeeded. The temporary mitigation that hid `muse-ember-1.1-free` was
reverted: `hiddenModels` is empty in both settings and preferences, the model
is back in favorites and recent, and `defaultModel` is restored to
`opencode/deepseek-v4.1-flash-free`; backups are under
`~/.local/state/cachyos-config-backups/20261225-193116-kDSlTZlz/`. A live
re-test on Muse is currently blocked only by the exhausted free quota
(HTTP 429 `FreeUsageLimitError`, reset expected ~19:55 UTC on 2026-12-25).

Post-change review 2026-12-25: one real defect was found and fixed —
`getty@tty1.service` had stayed enabled, so `getty.target` wanted both it and
the new `kmsconvt@tty1.service` at boot and the unit's `Conflicts=getty@tty1`
made the outcome a race; it is now disabled (`kmsconvt@tty1` is the only tty1
unit, and the `OnFailure=getty@tty1.service` fallback still covers failures).
The chrony NTS handshake was verified through the Unix socket (`run0 chronyc -N
authdata`) after the plain `chronyc authdata` form was found to answer
"501 Not authorised" over unprivileged UDP. Everything else checked clean:
chrony synchronized, kmsconvt@tty1 active with tidy logs and `ly@tty2`
untouched, terminfo for `TERM=kmscon` present, Waybar/Sway and all three
Waybar emitters running, 0 failed units, 0 orphans, `pacman -Qkk` clean
(chrony.conf's checksum note is the intentional `backup=` modification), live
files identical to the repo, and no new goal-mode drain errors since the
objective was shortened. Kept after review: `logrotate` (its timer rotates the
chrony/snapper/bootlog configs in `/etc/logrotate.d`), `gpm` (required by
libnewt), `dnsmasq` (later removed in the 2026-12-31 cleanup and reinstalled as the
NetworkManager connection-sharing optional backend — see the cleanup note
above), and `wofi`
(`fuzzel` is the more actively maintained launcher, but the launcher and
power-menu are customized on both hosts; recorded as a preference switch, not
applied).

Old-option disposition 2026-12-25: the replaced components were not (and
mostly cannot be) uninstalled, by design. `systemd-timesyncd` and
`getty@.service` are units inside the `systemd` package, so removing them
would mean removing systemd; timesyncd is now disabled **and masked**
(symlink to /dev/null, the same belt-and-braces Ubuntu uses with chrony) and
getty@tty1 is disabled while remaining available as the `OnFailure` fallback
for kmscon. `sudo` stays installed because `update-all.sh`, `sync.sh deploy`
and `sudo micro` still use it, and Ubuntu parity needs it there. The
`iptables` package stays because UFW drives it, but it is the nf_tables-backed
build (`iptables v1.8.13 (nf_tables)`), so the legacy xtables backend is not
in use. The `dbus` package remains for the client libraries and `dbus-send`
while `dbus-broker` serves both buses. The one true package-level swap,
zlib → `zlib-ng-compat`, was already made by CachyOS itself. `pacman -Qdtq`
reports zero orphans, so the switches left no leftover packages.

Chrony follow-up fix 2026-12-25 (evening): a stability re-check found that
after the NTS restart chrony had stopped disciplining the clock — the journal
repeated "Can't synchronise: not enough selectable sources", `chronyc
sources` showed no `*` selection, and the tracking Ref time had been frozen
for ~40 minutes while the clock free-ran on the drift estimate. The
`minsources 2` strictness could not be satisfied on this network (the pool
entries sat at `?` and only one source was selectable at a time), so the
config was relaxed to chrony's default `minsources 1`, the 100 ppm
`maxupdateskew` tightening was dropped (default 1000), and a second
NTS-authenticated source (`ptbtime1.ptb.de`, stratum 1) was added. After
restart: `^*` selection within seconds, Ref time advancing across checks
two minutes apart, zero "Can't synchronise" lines, and the clock slewing
actively back into sync. Lesson recorded: a single `tracking` snapshot is
not proof of healthy NTP — the reference time must be seen advancing over
repeated checks.

Live re-check 2026-12-25 18:50 UTC: chrony is healthy (`^* ptbtime1.ptb.de`,
tracking advancing, zero "Can't synchronise" since the 17:07 UTC restart), no
failed units, `kmsconvt@tty1`/`ly@tty2` active, timesyncd masked and getty@tty1
disabled. The running kernel is `7.4.0-1-cachyos-bore-lto` and `bootctl status`
reports Current Entry `CachyOS.linux-cachyos-bore-lto` (booted 2026-12-23
19:00 local), so the 2026-12-11 "rc currently booted" note and the 2026-12-20
"reboot needed" reminder are superseded: the reboot happened but selected
bore-lto (`linux-cachyos-rc 7.4.rc7-1` remains installed with its module tree).
`/boot` and `/boot/limine.conf` are unreadable unprivileged, so the durable
Limine `default_entry`/ESP state cannot be re-verified here without elevation,
and kmscon's first-boot Plymouth→tty1 handoff still needs a reboot to test.

Post-reboot re-check 2026-12-27: the 11:14 boot runs kernel
`7.4.0-6-cachyos-bore-lto` (upgraded 2026-12-26 from `7.4.0-1`);
`chronyd`, `kmsconvt@tty1` (started 11:14:33 on `/dev/tty1`) and `ly@tty2`
are active, `systemd-timesyncd` remains masked and `getty@tty1` disabled, and
`chronyc tracking` reports synchronization via Cloudflare IPv6. The reboot
also exercised kmscon's boot-time start on tty1 (no separate visual check of
the Plymouth handoff was performed). `/boot`/Limine ESP remains unreadable
unprivileged.

WebGL2 / hardware acceleration 2026-12-27: Brave reported “WebGL 2 is
unavailable. Open in a browser with hardware acceleration” (WebGL2 is also
required for Google Meet backgrounds/blur; the separate Ubuntu Edge failure is
recorded in `ubuntu-thinkpad/README.md`). On CachyOS the long-running Brave
process launched on 2026-12-24 survived the 2026-12-25 package upgrade with
its old binary mapped, and by the pre-reboot check had fallen back to
software rendering: its GPU process ran with `--use-gl=disabled` and
`--gpu-recent-crash-count=3`. After the 2026-12-27 11:14 reboot, Brave Nightly
`1.104.26-1` launched fresh at 11:17 with a healthy GPU process
(`--gpu-recent-crash-count=0`, no `--use-gl=disabled`, no `--disable-gpu` on
renderers). The profile's `Local State` still has
`hardware_acceleration_mode_previous: true` and only the
`enable-force-dark@1` experiment enabled. Controlled CDP checks in isolated
temporary profiles using the wrapper's exact flags returned both WebGL2 and
WebGL1 with renderer `ANGLE (AMD, AMD Radeon Vega 8 Graphics (radeonsi raven
ACO), OpenGL ES 3.2)`; adding `--disable-gpu` reproduced WebGL2/WebGL both
unavailable, while `--disable-gpu --enable-unsafe-swiftshader` gave software
SwiftShader WebGL2 only. The wrapper needed no change (it forces neither GPU
nor software rendering): if the error recurs, fully quit and relaunch Brave
(or reboot) so a stale GPU-crash-fallback process is replaced, then check
`brave://gpu` and the GPU process command line; do not add `--disable-gpu`.

Maintenance pass 2026-12-27 (afternoon): no failed system or user units, zero
orphan packages, and `checkupdates`/`paru -Qua` report zero pending updates
(the only boot error is the harmless `virt/tdx: TDX not supported by the host
platform` line). The recurring paru clone-cache regrowth was traced to the
native/nightly AUR builds keeping every downloaded upstream artifact as
untracked files: `~/.cache/paru/clone` had reached 3.7 GiB (2.1 GiB /
30 files in `firefox-nightly-bin`, 1.1 GiB / 6 files in `brave-nightly-bin`,
548 MiB / 2 files in `visual-studio-code-insiders-bin`). `CleanAfter` was
added to the tracked `home/.config/paru/paru.conf` (and deployed live) so paru
removes untracked files after each successful installation while keeping the
clone repositories/directories; the existing 38 untracked artifacts were
cleared with `git clean -fd` per clone after confirming paru/makepkg were
idle. The clone cache shrank to 5.5 MiB (PKGBUILDs and other tracked files
intact), and `/` free space rose from 65 GiB to 69 GiB (71% used). `paru -Q`
parses the updated config without warnings. `paru -Sc` remains the explicit
manual cleanup for cached AUR packages and untracked files (as the
`Package cache` note in `update-all.sh` says); `CleanAfter` only removes
untracked files after a successful install. Also fixed the `cleanup` alias in
the tracked `home/.zshrc` (deployed live): it is now a function that prints a
message when `pacman -Qtdq` is empty instead of running `pacman -Rns` with no
targets, and passes orphan package names as separate arguments (verified with
zero- and two-orphan stubs). `zsh -n` and ShellCheck pass.

Ubuntu GPU-freeze research 2026-12-27: raw logs are now tracked in
`gpu-crash/` (Nov 17 boot) and `crash-logs/` (Dec 15 crash and Dec 22 boot).
The exact `GT0: GUC: TLB invalidation response timed out` signature of
upstream i915 issue 14469 and Launchpad 2085434 is confirmed on this laptop:
48 lines on Nov 17 (BIOS 1.19, PSR default) and 42 lines on Dec 15 (BIOS 1.21,
`i915.enable_psr=0`), both followed by forcewake timeouts, `GPU HANG`, a soft
lockup and failed GuC reinitialization. The Dec 22 log has no i915 signature
(it ends after a failed hibernate -> s2idle resume at 12:21:06). Intel's
stated fix threshold is CSME/PCODE firmware >= 18.1.18.2644 delivered through
an OEM update, not a newer Ubuntu kernel or `xe`/`i915.enable_*` parameters —
but this is vendor guidance, not a confirmed permanent fix: issue 14469 is
still open, and Dec 2026 reports show the hang on newer kernels with old
CSME (18.0.15.2515). Update 2026-12-27: the read-only ME check ran on the
ThinkPad — active CSME is already **18.1.21.2911** (newest Corporate ME;
fwupd reports "No updates available"). `fwupdmgr get-history` confirms
that version was successfully installed **2026-09-18**, before both the
Nov 17 and Dec 15 hangs; the Dec 15 crash therefore conclusively makes this
laptop a counterexample to CSME >= 18.1.18.2644 being a sufficient or
permanent fix on this hardware. No ME update remains to flash. Historical
2026-12-22 owner output shows the earlier RC6 unit was installed, enabled
and active and both RC6 residency values stayed constant over 20 s; the
hardened unit from 2026-12-28 still needs deployment and verification, and
the hold has not been shown to prevent a recurrence. Edge GPU handling
(software GPU unless the RC6 guard is active) is an app-specific exposure
reduction, not a system fix; the guard-gated wrapper, both desktop entries
and rewriting generated PWA launchers that bypass the wrapper are pending
verification. Next steps are RC6/Edge state verification, an
upstream counterexample report, and Lenovo/IT hardware diagnostics. Sources,
affected models, Lenovo package details, and IT escalation PENDING commands
are recorded in `ubuntu-thinkpad/README.md`. No CachyOS files were changed by
this research; the Ubuntu `i915-rc6-hold.service` guard remains a temporary
workaround.

Performance pass 2026-12-29 (second): replaced the remaining periodic helper
polls/forks. Shared `media-idle-inhibit.sh` is now event-driven via
`dbus-monitor` (MPRIS Player properties plus `NameOwnerChanged`) and
`pactl subscribe`, with a per-user FIFO, 0.05-second burst coalescing, 60-second
safety refresh, 5-second fallback if a watcher is missing/dies, `timeout 3` on
external queries, and HUP/TERM cleanup; the Ubuntu copy is byte-identical.
`network-traffic.sh` now sleeps through a bash self-pipe (`read -t`) instead
of forking `sleep` every second, escapes the SSID only when it changes, reads
wired speed without `cat`, and derives the Wi-Fi channel from `iw link`'s
frequency (only falling back to `iw dev ... info` when absent). Ubuntu
`netspeed.sh` was converted to bash with `printf -v` formatting, pure-Bash
metadata parsing and nmcli unescaping, cached `iw` lookup, self-pipe wait, and
channel derivation with the same fallback. Isolated 20-second runs measured
`network-traffic.sh` 0.65% → 0.33% of one core, `netspeed.sh` 1.78% → 0.34%,
and `media-idle-inhibit.sh` 0.76% → 0.38% including one startup refresh
(0.00% steady state). Mock event tests, network fixture tests, ShellCheck,
pyflakes, both Python suites (16 + 20), and output/JSON parity checks passed.
CachyOS live copies were deployed with backup
`~/.local/state/cachyos-config-backups/20261229-162049-5KrqvuCL`; Waybar was
reloaded, `media-idle-inhibit.sh` restarted (one `dbus-monitor` plus one
`pactl subscribe` child, inhibitor held while Brave was Playing, lock held),
and live JSON output verified. The notification and audio-output fallback
loops were also changed to use bash self-pipe waits instead of spawning a
`sleep` child every 5 seconds when their D-Bus/PipeWire watcher exits. Ubuntu
deployment remains in the PENDING bullet in `ubuntu-thinkpad/README.md`.

Performance follow-up 2026-12-29 (third): a review of the live event-driven
`media-idle-inhibit.sh` during an active Brave session found the helper
averaging ~1.7% of one core (4.25 s user + 36.7 s system over 40 minutes,
2.32M read syscalls): bash's `read` consumes a FIFO one byte per syscall,
`dbus-monitor` had written 2.17 MB of multi-line signal blocks (Chromium
emits bursts of MPRIS property changes, and playerctld re-emits each one).
The watcher now pipes through
`grep --line-buffered -oE 'member=(PropertiesChanged|NameOwnerChanged)'`,
so the parent reads one ~27-byte token per event, and cleanup sweeps the
whole watcher pipeline (`pkill -TERM -P $$`) since `$!` only names the grep
end. Idle cost stays 0.00% (verified frozen while paused); a measured burst
of 100 synthetic MPRIS signals cost ~1.1 ms CPU per event including the
coalesced refreshes (~2,700 token bytes read instead of ~66,000), so the
active-session average drops roughly tenfold to ~0.2%. Live re-deployed with
backup `~/.local/state/cachyos-config-backups/20261229-171113-DziE0J8Z`;
verified live: token delivery end-to-end via a synthetic `gdbus emit`, idle
freeze, a silent `pw-play` stream toggling the inhibitor on and off, and the
`dbus-monitor → grep → FIFO` fd topology. The Ubuntu copy is byte-identical
and its deployment remains in the PENDING bullet.

System memory audit 2026-12-29: the Ryzen desktop has only 7.55 GiB RAM and
the pressure is real: 6.9 GiB used, 0.66 GiB available, zram (12 GiB, zstd,
explicitly sized in `/etc/systemd/zram-generator.conf`) already holding
2.5 GiB of swapped pages compressed into ~1.0 GiB (2.4x), kswapd reclaiming
~2,500 pages/10 s, and memory PSI showing intermittent ~1% stalls with zero
direct reclaim — squeezed but stable. PSS breakdown: Brave 3.66 GiB across
24 processes (about 550 MiB of that in five extension processes; Dark Reader
is redundant with the already-enabled built-in WebContentsForceDark and is a
removal candidate), the OpenChamber/OpenCode agent tooling 0.84 GiB, kernel
(slab + page tables) ~0.5 GiB; Waybar (20 MiB), PipeWire (17 MiB) and
qBittorrent (11 MiB, still paused) are healthy. The dominant single item is
one Brave renderer — ~2.9-3.1 GiB oscillating with bursty GC (not a
monotonic leak), 27 threads, constant 13% CPU, ~700 MiB already in zram —
which is 38% of physical RAM for one tab; it is one of the browser-start
renderers (client-id 21; Brave was launched on the GitLab issue-14469 URL).
The user closed it after identifying it in Brave's own Task Manager
(Shift+Esc with the "Process ID" column). Within minutes the effect showed:
available memory 0.66 → 2.7 GiB, memory PSI ~1.2% → 0.00, zram data
2.7 → 1.4 GiB, and the largest remaining Brave renderer fell from 2.9 GiB to
0.76 GiB. In-browser follow-ups still open for the user: enable Memory
Saver in `brave://settings/performance`, remove Dark Reader (redundant with
the already-enabled built-in WebContentsForceDark), audit the remaining
extensions.

Two system gaps were closed by the user's deploy (one sudo block):
`systemd-oomd` was installed but disabled — nothing protected against a
hard kernel OOM under the original pressure — and is now enabled and active
(`systemctl enable --now systemd-oomd.service`; `oomctl` shows the 90%
swap / 60% pressure defaults). THP moved from `always` to `madvise` via the
new repo file `system/etc/tmpfiles.d/99-memory-tuning.conf`, installed with
`sudo install -D -o root -g root -m 644 system/etc/tmpfiles.d/99-memory-tuning.conf /etc/tmpfiles.d/99-memory-tuning.conf`,
applied immediately with `sudo systemd-tmpfiles --create
/etc/tmpfiles.d/99-memory-tuning.conf` and re-applied at boot by
systemd-tmpfiles-setup.service. The file was committed only after the
deploy so `sync.sh check` stayed green. Verified live: `ksm/run` prints 1,
`transparent_hugepage/enabled` shows `[madvise]`, `systemd-oomd` is active.

KSM correction (same day): enabling KSM turned out to be inert for this
workload. Mainline KSM only scans memory that applications explicitly
mark `madvise(MADV_MERGEABLE)`, and no process on this host has a single
mergeable VMA (no `mg` VmFlags in any `/proc/*/smaps`; `full_scans` stays 0
and ksmd idles at 0% CPU) — Chromium and Electron never opt in, so the
"dedup across the 24 Brave processes" expectation does not apply. The KSM
lines are kept anyway: while no mergeable region exists ksmd sleeps with
zero wakeups, and the setting applies to opt-in workloads such as
QEMU/KVM guest RAM if those ever run here. KSM savings, if ever non-zero,
are read with
`awk '{printf "%.0f MB\n", $1*4/1024}' /sys/kernel/mm/ksm/pages_sharing`.
Undo for the whole tuning: `echo 0 | sudo tee /sys/kernel/mm/ksm/run`,
`echo always | sudo tee /sys/kernel/mm/transparent_hugepage/enabled`,
`sudo rm /etc/tmpfiles.d/99-memory-tuning.conf`,
`sudo systemctl disable --now systemd-oomd.service`.

Scheduler evaluation 2026-12-30: the running
`7.4.0-6-cachyos-bore-lto` kernel uses BORE on top of EEVDF
(`CONFIG_SCHED_BORE=y`, `sched_bore=1`, CachyOS default burst tunables,
`sched_autogroup_enabled=1`). On this 4-core/8-thread Ryzen 5 3500U,
`acpi-cpufreq` + `schedutil` is the only available driver/governor path (no
CPPC, so no `amd_pstate`). `/sys/devices/system/cpu/cpufreq/boost` is 1 on
AC and observed `scaling_cur_freq` reaches ~3.07 GHz even though
`scaling_max_freq` reports the 2.1 GHz base P-state; `cpupower`'s "boost not
supported" line is misleading, boost is demonstrably active. A temporary C
wake-latency probe (nanosleep overshoot, nice 0, tiny timer slack)
measured idle p50/p95/p99/max 25.7/40.8/52.6/161 µs (2000 iterations); with
all eight CPUs saturated by pinned nice-0 busy loops, 1 ms timers held
23.0/35.5/76.4/641 µs (2500 iterations) and 16 ms frame-style timers
29.5/35.4/46.2/193 µs (500 iterations). The artificial burst raised CPU PSI
only transiently (`some avg10` 0.07 → 8.14 during the hogs, 0.23 shortly
after), package temperature reached ~62 °C (back to 57.8 °C minutes later),
and the boot journal showed no throttle/thermal warnings. Ananicy-cpp's
stock rules (browsers/terminals `Doc-View` nice -4, sway RR, PipeWire -12,
Waybar `Service` +10) remain in place; they adjust nice weights while BORE
adds burst penalties, and the earlier decision not to churn these rules
still stands.

sched_ext is installed (`scx-scheds`, `scx-tools`, `scx-manager`) but not
attached: `scx.service` is disabled/inactive,
`/sys/kernel/sched_ext/state` is `disabled`, and `/etc/default/scx` still
names the legacy `scx_cosmos`. `scx_loader.service` was D-Bus-activated
during inspection (disabled at boot) and is idle, with no BPF scheduler
loaded. It stays unloaded: CachyOS documents BORE for interactive/gaming
workloads and EEVDF as the general-purpose default; the Phoronix June 2026
BORE benchmark found throughput essentially matching the default EEVDF
kernel (slightly behind on geometric mean); and a published full-saturation
evaluation of sched_ext on a 32-thread Ryzen found `scx_lavd`/`scx_bpfland`
wake p99 of 3.1/1.0 ms versus 63 µs for EEVDF (though that thread count is
not directly comparable to this 8-thread host, the slice-wait direction is
the same risk when all 8 threads are runnable). Conclusion: keep BORE and
the packaged priorities; there is no measured reason to switch to EEVDF or
sched_ext for this browser-heavy 4c/8t APU. If UI stutter is perceived later,
EEVDF can be A/B-tested on the same kernel with
`echo 0 | sudo tee /proc/sys/kernel/sched_bore` and reverted with
`echo 1 | sudo tee /proc/sys/kernel/sched_bore` (until reboot; persist a
`kernel.sched_bore = 0` sysctl drop-in only if EEVDF clearly wins).

Shell and Waybar helper startup pass 2026-12-30: profiling found two
per-shell costs in `home/.zshrc`. The distro
`/usr/share/cachyos-zsh-config/cachyos-config.zsh` defines
`alias cleanup="sudo pacman -Rsn $(pacman -Qtdq)"`, which eagerly runs
`pacman -Qtdq` for ~0.3 s on every shell start; the `cleanup` function below
replaces that alias anyway, so a temporary `pacman` function now short-circuits only
`-Qtdq` (returning 1 like the empty real query) while sourcing the distro
defaults, then `unfunction pacman` restores the real command. The same file
was also letting the distro alias shadow the tracked `cleanup` function;
`unalias update cleanup` now leaves the intended function active (verified
`whence -w cleanup` is `function`, `alias cleanup` is absent, and the function
body is intact). The duplicate `[[ ! -f ~/.p10k.zsh ]] || source ~/.p10k.zsh`
line was removed because the distro config already sources `~/.p10k.zsh`, and
the fastfetch banner is now gated on stdout being a real terminal
(`[[ -t 1 ]]`), so scripted or piped shells neither pay ~0.33–0.4 s nor emit
banner output into captured stdout while real terminals still show it. A/B
timings using the old and new `.zshrc` in temporary `ZDOTDIR`s (9 runs each,
alternating): non-TTY `zsh -i -c exit` with fastfetch shimmed 0.521 s → 0.210 s
(60% faster, ~0.31 s saved); with real fastfetch 0.977 s → 0.210 s (79% faster,
~0.77 s saved; fastfetch still runs for interactive TTY shells). Final shell
state matches the old baseline except the intended `cleanup` alias → function
fix, and real `foot` answers fastfetch's terminal queries in 0.31–0.39 s, so
its modules were left unchanged. `network-traffic.sh` now loads the metadata
cache once into shell variables instead of re-reading its NUL fields every
tick, snapshots `/proc/net/route` and reparses only when the content changes
(still read every second so failover is immediate), loads and persists the rate
state in memory while still writing the state file each tick, caches the
wireless-interface check per interface, and checks the exact parent PID on the
first tick and every 30 ticks with a cheap `kill -0` in between. Output,
tooltips, the 1-second cadence and the 15-second metadata refresh are
unchanged: raw JSON output is byte-identical to the old script for wireless and
wired fixtures, all 18 network fixture tests pass, dynamic route failover
(wlan0 → eth0) and expired-metadata refresh were verified, and the 250-loop
CPU benchmark fell from ~0.81 ms to ~0.55 ms per tick (~32% less); a 45-second
isolated sample measured 0.200% → 0.156% of one core, and the reloaded live
helper averaged 0.150% over 60 s with its state file updating every second.
Both CachyOS files were deployed with backup
`~/.local/state/cachyos-config-backups/20261230-122656-JuGHYe66`; Waybar was
reloaded in place (one Waybar process, fresh emitters, live JSON verified),
ShellCheck, `zsh -n`, both Python suites (16 + 20) and `sync.sh check` pass
(124/124 non-root live files match; the four root-only files remain
UNVERIFIED without sudo). Ubuntu has its own `.zshrc` and `netspeed.sh`; this
pass requires no Ubuntu deployment.

Waybar update widget fast-click pass 2026-12-30: clicking the updates widget
used to stall after the "Available updates" heading because `update-all.sh`
re-ran `checkupdates` (~1.1 s), `paru -Qum` (~1.4 s), `paru -Qmq` (~0.8 s)
and `flatpak remote-ls --updates` (~0.25 s) before reaching `auth_sudo`
(~3.5 s of live checks before the sudo prompt, plus the fastfetch banner).
`check-updates.sh` now writes an atomic snapshot
(`~/.local/state/waybar-updates/snapshot`) after each successful check with
the timestamp, repository/AUR/Flatpak/devel counts, Flatpak availability and
the prefixed pending package lines; it also records the installed devel
package count via `paru -Qmq`. Normal `update-all.sh` runs load that snapshot,
immediately print counts, last-checked age and grouped Repository/AUR/Flatpak
package lines, and prompt for sudo before any network query. A missing or
malformed snapshot falls back to an immediate sudo prompt with an honest
"not cached" note and lets Paru show the live upgrade plan; snapshots older
than 2 hours warn but remain usable. Existing package-state change detection
and notifications are unchanged, and failed checks keep the previous
snapshot. `--dry-run` and the post-upgrade count check remain live.
`check_other_updaters` ignores the checker's read-only `paru -Qum`/`paru -Qmq`
queries so an hourly check cannot block a click. The tracked regression suite
`tests/test_waybar_updates.py` now covers the cached list, read-only Paru
query filtering, missing/malformed/stale fallbacks, no pre-sudo live checks,
dry-run behavior, snapshot preservation on failure and notifications, and runs
in CI with the other suites. The live click path with a stub sudo reached
`auth_sudo` in 0.157 s without the banner (0.074 s in the isolated fixture).
Both CachyOS scripts were deployed
with backup
`~/.local/state/cachyos-config-backups/20261230-124356-qaTDVJ`; the real
checker ran (4.15 s, 0 updates, snapshot created) and Waybar's update
indicator was refreshed. ShellCheck, `bash -n`, both Python suites (16 + 20),
`sync.sh validate` and `sync.sh check` pass. Ubuntu has its own
`update-all.sh` and `updates.sh`; no Ubuntu deployment is required.

IdeaPad power-profile boot-ordering fix 2026-12-30 (verified 2026-12-31):
the 2026-12-27 11:14 boot ran the old `Type=oneshot` unit and showed a ~33 s
userspace graphical-target time because `multi-user.target` waited ~25 s for
`powerprofilesctl` while the D-Bus-activated `power-profiles-daemon.service`
was ordered after `multi-user.target`. Commit `d95290b` changed the unit to
`Type=exec`; after the 2026-12-31 Secure Boot reboot, `systemctl show -p
Type -p ExecMainStatus ideapad-power-profile.service` reports `exec` and
`0`, and `systemd-analyze` reports `graphical.target reached after 3.589s
in userspace` (down from the old ~33 s). This closes the reference in the
2026-12-10 audit above.

System maintenance and optimization pass 2026-12-30 (evening): no failed
system or user units, zero orphan packages, `checkupdates` reports zero
pending updates, no `.pacnew`/`.pacsave`, journal is 80.3 MiB under the
256 MiB cap, root has 70 GiB free, zram holds ~1.9 GiB of swapped pages
compressed into ~0.76 GiB, `systemd-oomd` is active, the battery is on the
`power-saver` profile, and the helper stack measured 0.2% of one core
(network-traffic 0.20%, calendar/notifications 0.03% each, the rest 0.00%).
Two optimizations were applied without root:

- **Waybar notifications emitter:** `notifications.sh` followed
  `dbus-monitor` raw, so each notification signal's multi-line body (47
  lines / 2,308 bytes for one Notify call including GetServerInformation and
  mako's ListNotifications) was walked by bash's read builtin. It now pipes
  through the same `grep --line-buffered -oE
  'interface=(...); member=...'` token filter used by `media-idle-inhibit.sh`
  (4 tokens / 246 bytes, ~9x less data) and sweeps the coproc's
  `dbus-monitor`/`grep` children recursively on cleanup so no monitor is
  orphaned when the script exits or Waybar restarts. The CachyOS and Ubuntu
  copies are identical. Deployed live with backup
  `~/.local/state/cachyos-config-backups/20261230-212928-49b63ed5`; Waybar
  was reloaded and shows one persistent emitter with one `dbus-monitor` and
  one `grep --line-buffered` child. Standalone live test printed `0 → 1 → 0`
  across a `notify-send` and `makoctl dismiss -a`; ShellCheck, `bash -n` and
  JSON validation pass. Ubuntu deployment is covered by its existing
  `PENDING(ubuntu)` script-fixes bullet.
- **Dotfiles backup priority:** `dotfiles-backup.service` now sets `Nice=10`
  and `IOSchedulingClass=idle`, keeping the periodic rsync/git push out of
  the foreground CPU and I/O path; the script is unchanged. Deployed live
  with backup `~/.local/state/cachyos-config-backups/20261230-213026-f7f71c48`
  and verified with `systemctl --user show` (`Nice=10`,
  `IOSchedulingClass=idle`).

Secure Boot/compositor pass 2026-12-30/31: the user chose to enable Secure
Boot with Limine and keep Windows Boot Manager bootable, and to keep both
`swayfx-git` and `scenefx-git` at newest upstream. Preparation is complete:

- **Secure Boot with Limine enabled (verified 2026-12-31):** enrolled the
  custom sbctl keys (`Owner GUID cf4f356b-00b4-4fc2-829f-7d0b963ed16d`) plus
  Microsoft keys with `sudo sbctl enroll-keys --microsoft`; original firmware
  PK/KEK/db/dbx backups remain root-only in `/root/efi-keys-backup/`.
  `sbctl status` reports Setup Mode Disabled, Secure Boot Enabled, Vendor
  Keys microsoft; `bootctl status` reports `Secure Boot: enabled (user)` and
  the kernel logs `Secure boot enabled`. `/etc/default/limine` (now
  collected into the repo) keeps `ENABLE_ENROLL_LIMINE_CONFIG=yes` and
  `ENABLE_LIMINE_FALLBACK=no`. `sbctl verify` reports
  `/boot/EFI/limine/limine_x64.efi` and both current kernels signed; the
  intentionally unsigned fallback `BOOTX64.EFI` and unsigned
  `limine_history/vmlinuz_sha256_*` history files remain expected (history
  kernels are verified via Limine's BLAKE2B config hashes; never sign the
  fallback without also enrolling its config hash). The pre/post hooks were
  exercised under Secure Boot: `snapper-cleanup.timer` ran
  `limine-snapper-sync` at 17:25:58, which rewrote `/boot/limine.conf`,
  printed `Config file BLAKE2B successfully enrolled.` and re-signed
  `limine_x64.efi`; the 21:15 reboot booted cleanly under Secure Boot, so the
  freshly enrolled hash is validated.
  **TPM2 LUKS unlock** is enrolled on `/dev/disk/by-uuid/6f883926-63cf-42ec-90a3-8e194840b2d0`
  as token 0 `systemd-tpm2` (PCR 7, SHA-256, PIN required, keyslot 1); the
  original passphrase keyslot 0 is intact and its fallback was verified with
  `cryptsetup open --test-passphrase --key-slot 0`. The reboot verification
  passed on boot ID `3c7c5218c5664ef9899bdad534961f8b` at 21:15:20 CET:
  Secure Boot `enabled (user)`, `systemd-cryptsetup@…` started 21:15:21 and
  finished 21:15:27 with `Result=success ExecMainStatus=0`, and the user
  reported the TPM PIN prompt instead of the full passphrase. Never remove
  keyslot 0.
- **Compositor decision (both git packages kept):** rebuilt/upgraded
  `swayfx-git` to `r7169.15f4b26d-1` (upstream master HEAD `15f4b26`;
  `sway --version` reports `swayfx version 0.6.2-15f4b26d`, based on sway
  1.12.0) and left `scenefx-git r349.40c7188-2` at upstream HEAD `40c7188`.
  Fixed the local `~/build/scenefx-git/PKGBUILD` (the AUR one is stale and
  flagged out of date): `provides=("libscenefx-0.5.so")` passes
  `makepkg --printsrcinfo`; future `scenefx-git` rebuilds must use that
  local PKGBUILD (`cd ~/build/scenefx-git && makepkg -si`), not paru's stale
  copy, and rebuild `swayfx-git` too if the scenefx/wlroots ABI changes.
- **Avahi:** kept enabled per the user's KDE Connect plan; duplicate mDNS
  warning with `systemd-resolved` is accepted (details in the audit
  findings below and the Ubuntu ledger).

Post-Secure-Boot config drift and updater guard (2026-12-31): collected the
live `/etc/default/limine` (enrollment flags) and `~/.config/mimeapps.list`
(Brave added as `x-scheme-handler/mailto` default) into the repo; repaired the
tracked/local Brave desktop override so its `MimeType=` line with `mailto` is
back inside `[Desktop Entry]` (the live drift had removed it from that group
and appended it to the last action group, leaving `gio mime` with no registered
handler) and restored mode 0644. Added `IgnoreDevel = scenefx-git` to
`~/.config/paru/paru.conf` (tracked) so future paru devel updates do not
rebuild the stale AUR `scenefx-git` PKGBUILD; use the local
`~/build/scenefx-git` recipe instead. `sync.sh check` passes with zero drift
again. The local battery now reports 18.09 Wh full / 35 Wh design (~52%
health; 2026-12-15 was 20.43 Wh; optional replacement only if runtime is
insufficient).

Post-Secure-Boot optional items resolved (2026-12-31): `cachyos-rate-mirrors`
is pinned to Belgium via `/etc/conf.d/cachyos-rate-mirrors.env`
(`RATE_MIRRORS_ENTRY_COUNTRY=BE`); the service logged `Using entry country: BE`,
completed `mirrorlist` and `cachyos-mirrorlist`, and exited
`Result=success ExecMainStatus=0`. Live and tracked `vm.swappiness` are now
150, and the successful hibernate/resume cycle is recorded below. Battery
health re-measured at 18.09 Wh full / 35 Wh design (≈52%); replacement is
optional and only warranted if runtime becomes insufficient. Legacy package
cleanup removed `bind`/`dnsmasq`/`lvm2`/`nfs-utils`/`sg3_utils`/`lsscsi`/
`os-prober`/`inetutils`/`lsb-release`/`cpupower` plus unused dependencies
(27.07 MiB) after installing `doggo` (verified resolving `example.com`);
`dnsmasq` was reinstalled as the NetworkManager sharing optional dependency,
and `mdadm`/`e2fsprogs`/`smartmontools`/`wget` remain. `pacman -Dk` reports
only the pre-existing stray `/var/lib/pacman/local/CACHY_UPDATE_NOTICE`
marker missing desc/filelist, not a dependency problem.

Hibernate retest 2026-12-31: `systemctl hibernate` froze `user.slice`, the
kernel allocated 619,926 snapshot pages (2,479,704 KiB, 76.96 MB/s), performed
`PM: hibernation` at 18:56:39 CET and returned at 18:58:07 CET with
`systemd-hibernate.service: Deactivated successfully` and `Result=success
ExecMainStatus=0`. The earlier ENOMEM was heavy-session memory pressure; the
12G swapfile and resume offset are working correctly.

Audit findings and decisions (2026-12-30/31; optional PENDING items are in
`ubuntu-thinkpad/README.md`):

- **Duplicate mDNS responders:** `avahi-daemon.service` (active/enabled,
  PID 705) and `systemd-resolved` mDNS (`resolvectl status`: `+mDNS` on
  wlan0) both run; boot logs report avahi's "Detected another IPv4/IPv6
  mDNS stack running on this host" and resolved's "another mDNS responder",
  and avahi logged a hostname conflict (`device-2.local`). **Decision
  2026-12-30: keep Avahi enabled** for future KDE Connect use (and possible
  printer/scanner discovery); do not disable `avahi-daemon`/its socket. The
  duplicate warning is accepted for now; if it becomes a problem, keep Avahi
  and disable systemd-resolved's mDNS instead (with `nss-mdns` for `.local`
  resolution) rather than breaking Avahi clients. Brave also binds 5353, so
  `ss -lunp | grep :5353` shows multiple responders regardless.
- **Mirror ranking entry country:** resolved 2026-12-31 — the boot run
  reached `network-online.target` before DNS resolution and fell back to
  `entry country: none`; the live override
  `/etc/conf.d/cachyos-rate-mirrors.env` now pins `RATE_MIRRORS_ENTRY_COUNTRY=BE`,
  and a manual service start logged `Using entry country: BE`, completed both
  mirror lists, and exited `Result=success ExecMainStatus=0`.

Regular paccache retention owns 246 candidates (385.2 MiB) until the next
timer; the three recent chrome_crashpad coredumps total 148 KiB and need no
action.
