# Ubuntu ThinkPad Sway DisplayLink

Working setup: Intel laptop panel plus Eizo EV2316W through a ThinkPad Hybrid
USB-C/USB-A DisplayLink dock (DUD9011D1), on Ubuntu 22.04.

## Live Ubuntu deployment ledger

This section is the handoff record between the personal CachyOS agent and the
Ubuntu agent. Update it on every remote pull, including a note for each relevant
change that was deployed, deferred, or intentionally skipped. The full protocol
is "Agent coordination" in `../README.md`; in short: run `bash sync.sh check`
after every pull (it reports this host's live drift and prints every open
PENDING bullet), classify each incoming commit by path, and record the outcome
here. Any action a host still owes is a bullet starting `- PENDING(host):`
with the exact command(s) and the date added; delete the bullet when done and
record completion in a normal bullet.

## Component modernization ledger (2026-12-25)

Reference: r/linux discussion
["What are some lesser known linux operating system components which have newer, better options? (like Pulseaudio/Pipewire, X11/Wayland)"](https://www.reddit.com/r/linux/comments/1ysu169/what_are_some_lesser_known_linux_operating_system/)
(~743 upvotes, 151 comments). Top suggestions: GRUB→Limine/rEFInd/systemd-boot,
iptables→nftables, dbus-daemon→dbus-broker, cron→systemd timers, sudo→run0/doas,
kmscon over the built-in VT, chrony over `systemd-timesyncd` (false-ticker
rejection), iwd, zlib-ng, and modern CLI tools.

Switched on CachyOS (2026-12-25):

- **Time sync: `systemd-timesyncd` → `chrony 4.9-1.1`.** Installed via
  `run0 /usr/bin/pacman -S --noconfirm chrony`; tracked config
  `system/etc/chrony.conf` uses two NTS-authenticated sources
  (`time.cloudflare.com`, `ptbtime1.ptb.de`; verify via
  `run0 chronyc -N authdata` — plain `chronyc authdata` over UDP answers
  "501 Not authorised", query via the Unix socket) plus an unauthenticated
  `pool 2.arch.pool.ntp.org` fallback, `minsources 1` (the initial
  `minsources 2` left chrony free-running on this network with
  "not enough selectable sources" — fixed after live re-testing; see
  `../README.md`), `makestep 1.0 3`, `rtcsync`; `systemd-timesyncd`
  disabled **and masked** (it is a unit inside the `systemd` package and
  cannot be uninstalled separately; masking matches Ubuntu's own chrony
  practice), `chronyd` enabled and synchronized
  (`chronyc tracking` / `timedatectl`). Ubuntu already uses Chrony with
  the tracked public-fallback source; no Ubuntu switch needed.
- **Virtual console: built-in Linux VT/getty → `kmscon 10.1.3-1.1`.** Installed
  with the chrony transaction; tracked `system/etc/kmscon/kmscon.conf` sets
  `sb-size=10000`, `font-name=DejaVu Sans Mono`, `xkb-layout=us`, `term=kmscon`.
  `kmsconvt@tty1.service` is active, `autovt@.service` and
  `autovt@tty1.service` now point to `kmsconvt@.service`, and the unit's
  `OnFailure=getty@tty1.service` keeps a safe getty fallback. `ly@tty2.service`
  (the display manager) is untouched.
- **Privilege escalation: `sudo` → `run0` for polkit-native elevation.**
  systemd 263 provides `run0` (no setuid binary, same polkit/systemd IPC as
  `systemd-run`, caches auth per session); used for all 2026-12-25 root actions
  on CachyOS. `sudo` stays installed for script compatibility (`update-all.sh`,
  `sync.sh deploy`, `sudo micro`) and Ubuntu parity. Ubuntu 22.04 has systemd
  249 with no `run0`, so this is deferred there.

Already using the newer option on CachyOS (verified 2026-12-25, no change):
GRUB→Limine 12.12.0 (`default_entry: 2` = `linux-cachyos-rc`);
iptables→nftables (`iptables v1.8.13 (nf_tables)`, `nftables 1:1.7`);
dbus-daemon→dbus-broker 37 (system and user buses active);
cron→systemd timers (`paccache`, `fstrim`, `btrfs-scrub`, `dotfiles-backup`;
no cron daemon); zlib→`zlib-ng-compat 2.3.3`; PulseAudio→PipeWire 1.6.12;
snapper/snap-pac/limine-snapper-sync instead of timeshift;
nano→micro (`EDITOR`), top→btop, ls→eza (aliased), man pages→bat
  (`MANPAGER`), netstat→ss; `ripgrep`, `fd` and `duf` are installed as modern
  tools but not aliased over `grep`/`find`/`du`.

Kept deliberately (with reasons): `iwd` is installed but not made the
NetworkManager Wi-Fi backend — the thread itself notes upstream stalled, and
`wpa_supplicant` plus `99-wifi-noscan.sh` is working; `doas`/`sudo-rs` would
trade away sudo's rule/auditing features for script incompatibilities;
`systemd-homed` would replace the intentional LUKS full-disk encryption
(TPM2 enrollment remains an optional PENDING); init stays systemd 263 (timers,
run0, homed) rather than dinit/runit/openrc; `dust`/`zoxide` are optional CLI
tools rather than OS components.
- Modern CLI defaults (2026-12-31): conditional zsh aliases `top='btop'` and
  `df='duf'` were added to both `home/.zshrc` and `ubuntu-thinkpad/.zshrc`
  (only when the binaries exist), deployed live on CachyOS with backup under
  `~/.local/state/cachyos-config-backups/2026*/*` and verified via
  `zsh -ic 'alias top df'` (`top=btop`, `df=duf`). `grep`/`find`/`du` remain
  unaliased deliberately so scripts and sudo/root shells keep GNU behavior;
  `rg`, `fd`, `duf`, `bat`, `eza`, `btop`, `micro`, `tldr` remain available as
  explicit newer tools.
- CI quality gates extended (2026-12-31): `.github/workflows/check.yml` now
  adds `actionlint`, Clang C17 smoke compile, `permissions: contents: read`,
  a 20-minute timeout, shebang-based ShellCheck coverage including extensionless
  scripts, dynamic Pyflakes over all tracked Python, and new tests for the
  Snapper FIFO planner, Belgian calendar/helper output, Simulink tile helper,
  and repository integrity (YAML/JSON/JSONC/TOML parse + workflow gate checks).
  Added hermetic package-lock tests to `tests/test_waybar_updates.py` and
  `check-updates.sh`; `update-all.sh` lock-path override keeps tests independent
  of a live transaction. Workflow run steps explicitly force `shell: bash`
  because container jobs otherwise default to `sh`, and repository-integrity
  tests cover that setting. Unit tests are discovered dynamically from all
  tracked `test_*.py` files instead of hardcoded directories; `zsh -n` covers
  every tracked `.zsh`/`.zshrc`, and config parsing includes the entire tracked
  repo. Ubuntu runtime
  deployment: only the new aliases PENDING above (the Ubuntu test files are
  tracked without host changes); no Ubuntu script behavior changed by these
  CachyOS Waybar lock-path overrides.

- PENDING(ubuntu, optional): deploy the new conditional `top='btop'` and
  `df='duf'` aliases from `ubuntu-thinkpad/.zshrc` into the live
  `~/.zshrc` manually (the live file has host-specific edits; add the
  `if command -v btop`/`duf` blocks after the eza block rather than
  overwriting the whole file). Verify `zsh -n ~/.zshrc` and
  `zsh -ic 'alias top df'`. Added 2026-12-31.
- PENDING(ubuntu, optional, review-corrected): kmscon VT console replacement —
  **not applicable on Ubuntu 22.04**: kmscon is absent from the jammy archive
  (it re-entered Ubuntu only with the 24.04 noble sync from Debian) and GDM
  owns tty1 on Ubuntu (the session runs on tty2), so `kmsconvt@tty1` would
  displace the login screen. If the base ever moves to 24.04+: `sudo
  apt-get install -y kmscon && sudo systemctl enable --now
  kmsconvt@tty3.service` (spare VT only; the unit falls back to getty on
  failure); undo with `sudo systemctl disable --now kmsconvt@tty3.service`.
  Added 2026-12-25, corrected after review the same day.
- PENDING(ubuntu, optional): PipeWire audio instead of PulseAudio (the r/linux thread's headline example; Ubuntu 22.04 still runs PulseAudio as the audio server — verify first with `pactl info | grep 'Server Name'`). Jammy recipe: `sudo apt-get install -y pipewire-audio-client-libraries wireplumber` (this pulls the pipewire-pulse replacement; confirm names with `apt-cache policy pipewire-pulse`), then `systemctl --user enable --now pipewire pipewire-pulse wireplumber && systemctl --user mask pulseaudio.service pulseaudio.socket`; verify `pactl info` reports "PulseAudio (on PipeWire ...)". Undo: `systemctl --user unmask pulseaudio.service pulseaudio.socket && systemctl --user disable --now pipewire pipewire-pulse wireplumber`. Lower priority than the GPU-freeze work; skip if it complicates the corporate image. Added 2026-12-25.
- PENDING(ubuntu, optional): dbus-broker instead of dbus-daemon (2026-12-25 r/linux ledger) — `sudo apt-get install -y dbus-broker && sudo systemctl enable --now dbus-broker.service` (conflicts with `dbus.service`; check GlobalProtect/Ansible compatibility first; undo with `sudo systemctl disable --now dbus-broker.service && sudo systemctl enable --now dbus.service`). Added 2026-12-25.
- PENDING(ubuntu, optional): deduplicate mDNS responders (2026-12-30 audit, from the CachyOS duplicate-stack finding) — check `systemctl is-active avahi-daemon` and `resolvectl mdns`; if both report active, pick one stack. On CachyOS `systemd-resolved` mDNS is primary and `avahi-daemon` is the redundant one (0 KDE Connect devices, cups inactive, nsswitch resolves via `resolve`), while Ubuntu may need avahi's D-Bus API for printers or KDE Connect — verify those first. To keep resolved and disable avahi: `sudo systemctl disable --now avahi-daemon.socket avahi-daemon.service`; verify `resolvectl status` still shows `+mDNS` and `getent hosts <host>.local` works; undo with `sudo systemctl enable --now avahi-daemon.socket avahi-daemon.service`. Added 2026-12-30.
- Ubuntu classification note: `run0` is deferred because Ubuntu 22.04 ships systemd 249; Chrony and nftables-backed UFW are already the Ubuntu direction (`iptables -V` should report `nf_tables` — verify on host).

CachyOS review pass (2026-12-25, after the switches above):

- **Boot-wiring fix:** `getty@tty1.service` had stayed enabled
  (`getty.target.wants/getty@tty1`) alongside the new `kmsconvt@tty1.service`,
  so `getty.target` wanted both at boot and the `Conflicts=getty@tty1` line
  made the winner a race. `run0 systemctl disable getty@tty1.service` was
  applied; `kmsconvt@tty1` is now the only tty1 unit (the
  `OnFailure=getty@tty1.service` fallback still works for a disabled unit).
  Ubuntu does not need the equivalent: GDM owns tty1 there.
- **`sudo` → `run0` completed for interactive use:** the CachyOS `mirror`,
  `fixpacman` and `cleanup` zsh aliases now use `run0` (Ubuntu's `.zshrc`
  keeps `sudo` — systemd 249 has no `run0`).
- **Kept after review:** `logrotate` (its active timer rotates the
  chrony/snapper/bootlog files in `/etc/logrotate.d` — do not remove);
  `gpm` (required by `libnewt`); `dnsmasq` (explicitly installed, inactive,
  referenced by nothing in the repo — an optional `pacman -Rns dnsmasq`
  cleanup candidate, left to the user); `wofi` (both hosts use it, with a
  customized launcher and power-menu; `fuzzel` is the more actively
  maintained alternative but this is a preference switch — recorded, not
  applied). `duf` is already installed for `du`; `dust`/`zoxide` remain
  optional CLI niceties, not OS components.

Objective completion status (2026-12-25): every component switch the r/linux
thread suggests that is applicable to CachyOS has been made or was already in
place, each verified live (chrony with two NTS-authenticated sources — `^*`
selection and advancing reference time confirmed over repeated checks,
timesyncd disabled+masked, kmsconvt@tty1 active with getty@tty1 disabled and
the OnFailure fallback kept, autovt repointed, run0 aliases live in `.zshrc`,
chronyd/kmscon units enabled). The first-boot exercise of kmscon completed on
the 2026-12-27 11:14 reboot (`kmsconvt@tty1` started on tty1; see the
verification bullet below; the visual Plymouth→kmscon handoff was not
separately observed). For Ubuntu, this ledger is the deliverable: dbus-broker
and PipeWire-audio are the actionable optional switches (with install,
verify and undo commands above); kmscon is not applicable on 22.04; run0
needs systemd 256+; chrony and the nftables-backed UFW are already Ubuntu's
direction.

- `2026-12-27` component-modernization boot verification (re-checked live
  `2026-12-30`): the 11:14 reboot started `kmsconvt@tty1` at 11:14:33
  (`using tty /dev/tty1`, DRM 2D backend on eDP-1, DejaVu Sans Mono 27),
  `getty@tty1` stayed disabled/inactive with no tty1 race, and
  `systemctl --failed` lists zero failed units. Live re-checks on 2026-12-30:
  `chronyd` active and synchronized (`time.cloudflare.com`),
  `systemd-timesyncd` masked+inactive, `kmsconvt@tty1` active+enabled,
  `autovt@.service` and `autovt@tty1.service` -> `kmsconvt@.service`,
  `ly@tty2` active, `dbus-broker` active for system and user buses,
  `iptables v1.8.13 (nf_tables)`, `nftables v1.1.7`, `PulseAudio (on
  PipeWire 1.6.12)`, `zlib-ng-compat 2.3.3`, `limine 12.12.0`, `run0` from
  systemd 263, no cron daemon, `iwd 3.12` installed but inactive/disabled
  (deliberate), and the timers `paccache`, `fstrim`, `btrfs-scrub@-`,
  `snapper-cleanup`, `weekly-snapshot` (system) and `dotfiles-backup` (user)
  are scheduled. The r/linux reference thread could not be re-fetched on
  2026-12-30 (Reddit returned 403; PullPush/Arctic Shift mirrors had no
  record), so the 2026-12-25 capture in this ledger remains the reference.
- `2026-12-24` (CachyOS pull classification): pulled `9475d1c` — Ubuntu-only
  (Meteor Lake i915 RC6-hold service, `pavucontrol.ini`, `apply-root-pending.sh`
  and ledger classifications); no CachyOS deployment required. The RC6 freeze
  issue is Intel-specific, unlike this host's AMD Raven GPU.
- PENDING(ubuntu): **GPU freeze workaround and root items** — from the
  repository root run `sudo bash ubuntu-thinkpad/apply-root-pending.sh`. It
  saves the freeze kernel log to `~/crash-logs/`, installs and enables the
  hardened `i915-rc6-hold.service` (holds every matching
  `i915_forcewake_user`, fails if none), verifies that RC6 residency is
  readable, non-empty and stops advancing, and applies the battery helper,
  root Micro and LLMNR items. A 2026-12-22 owner run installed the earlier
  single-match unit and showed it `enabled`/`active` with stable residency
  over 20 s (see the 2026-12-22 entry); re-run for the hardened unit and
  remaining verification. Added 2026-12-22; updated 2026-12-28.
- `2026-12-22`: another hard freeze (boot ended abruptly at 12:21 on kernel
  `6.8.0-149`; `6.8.0-163` was installed afterwards and its changelog shows no
  Meteor Lake GT/GuC/forcewake fix). The collected kernel log is now tracked at
  `crash-logs/freeze-2026-12-22-kernel.log` (BIOS 1.21, `i915.enable_psr=0`):
  it has no `GPU HANG`, no forcewake timeout, no `GT0: GUC: TLB invalidation`
  line, no GuC failure and no soft lockup. At 12:20:13 a direct hibernation
  attempt failed after snapshot allocation because `xhci_hcd` returned `-16`
  (`failed to freeze async`); it exited at 12:20:43, fell back to s2idle,
  resumed at 12:20:46, and the log stops at 12:21:06 during Wi-Fi
  re-authentication. This is **not confirmed as the same i915/GuC hang**; it
  points to a suspend/hibernate path anomaly or an unlogged freeze. Workaround
  chosen: block RC6 by holding i915's debugfs `forcewake_user` open. Upstream
  [i915 issue 14469](https://gitlab.freedesktop.org/drm/i915/kernel/-/issues/14469),
  as summarized in
  [Dasharo #1786](https://github.com/Dasharo/dasharo-issues/issues/1786),
  ties this Meteor Lake GuC failure to RC6 wake-up. It is a workaround, not a
  proven fix on this laptop, and costs idle power. Check:
  `cat /sys/class/drm/card*/gt/gt*/rc6_residency_ms` twice; the values must
  be readable, non-empty and not change. Undo:
  `sudo systemctl disable --now i915-rc6-hold.service`.
  If it still freezes with RC6 blocked, the remaining routes are hardware
  diagnostics through IT/Lenovo and reporting the dated counterexample
  upstream; the latest ME firmware is already installed and no newer update
  is available. The earlier Ubuntu 24.04/newer-kernel idea is superseded by
  the research below; Intel's >=18.1.18.2644 CSME threshold did not prevent
  recurrence on this laptop.
  That evening the owner ran `apply-root-pending.sh`; the uploaded Copilot
  export (`gpu-crash/copilot-investigation.json`, request timestamp
  2026-12-22 18:14 +01:00) preserves the check: `i915-rc6-hold.service` was
  `enabled` and `active`, both `rc6_residency_ms` values stayed
  `3805673 4550596` across 20 seconds, and the installed battery helper,
  old single-match service and LLMNR drop-in matched the then-current
  repository. This confirms the original unit held RC6 on this single-i915
  laptop; it does not verify the hardened unit added in `a7d3317`.
- `2026-12-27`: **GPU freeze research: issue-14469 signature confirmed;
  Intel's CSME/PCODE >= 18.1.18.2644 threshold is vendor guidance, not a
  confirmed permanent fix (ME version confirmed 2026-12-27: already
  18.1.21.2911 — see the 2026-12-27 entries below).** Intel in
  [i915 issue 14469](https://gitlab.freedesktop.org/drm/i915/kernel/-/issues/14469)
  initially tied the GuC failure to a PCODE fix (released to OEMs April
  2025; it fixed the same symptoms on Windows, but Intel had no Linux
  internal repro). On 2026-03-11 Intel's `juswin.hsueh` stated: "As the
  Pcode fix comes from CSME, would need to update the latest OEM BIOS with
  CSME 18.1.18.2644 or above." Lenovo's separate ME firmware package lists
  MEFW plus PCODE/DCODE (and other components); its readme changes PCODE
  from `258.32894.0.20560` (MEFW 18.0.15.2515) to `258.32896.0.21264`
  (MEFW 18.1.18.2724 and 18.1.21.2911) and DCODE from
  `33026.32894.0.20560` to `33026.32896.0.21264`. The fix is firmware, not
  a kernel driver.
  **Evidence status:** raw logs are tracked at `gpu-crash/` (Nov 17 crash)
  and `crash-logs/` (Dec 15 crash and Dec 22 boot). The exact signature
  `GT0: GUC: TLB invalidation response timed out` appears on Nov 17
  15:12:59–15:15:10 on BIOS 1.19, kernel `6.8.0-149` (48 lines, seqnos
  3705080–3705127) and on Dec 15 11:09:09–11:11:11 on BIOS 1.21 with
  `i915.enable_psr=0` and `iommu=pt` (42 lines, seqnos 11397460–11397501),
  each followed by forcewake acknowledgment timeouts,
  `GPU HANG: ecode 12:0:00000000`, soft lockup, chip-reset timeouts,
  `MIA core expected to be in reset`, failed uC WOPCM init, `__uc_sanitize`
  warnings and `GuC initialization failed -EINVAL`. This confirms the
  issue-14469 signature across two boots and BIOS 1.19/1.21; PSR-off did
  not prevent the Dec 15 hang. The Dec 8 boot log was not uploaded and the
  Dec 22 log lacks the signature. [Launchpad 2085434](https://bugs.launchpad.net/ubuntu/+source/linux-signed-oem-6.8/+bug/2085434)
  tracks the same signature across Meteor Lake laptops;
  [Dasharo #1786](https://github.com/Dasharo/dasharo-issues/issues/1786)
  documents the RC6/RenderStandby mechanism and BIOS-toggle workaround.
  **Upstream status (checked 2026-12-27):** issue 14469 is still **opened**
  (160 notes, updated 2026-12-13). A ThinkPad P1 Gen 7 (mtnbikenc) still
  hung on BIOS 1.19 + CSME 18.0.15.2515, updated to 18.1.18.2724 via LVFS
  on 2026-04-12, and reported no TLB hang through 2026-04-21 (26 days) but
  explicitly called that too early; suspend/resume failures persisted. A
  ThinkPad P16s Gen 3 (juanfieldai, 2026-12-08) still hung on kernel 7.0
  with BIOS 1.27 but old CSME 18.0.15.2515, and Intel (`cchen50`) asked
  them on 2026-12-09 to try CSME 18.1.21.2911 via LVFS; no outcome was
  posted. A Sep 2026 hang on CSME 18.1.21.2911 lacked the TLB signature and
  the maintainer identified it as a separate userspace/Mesa issue. The
  original reporter reported ~6 months crash-free on unchanged firmware
  (driver changes suspected). At research time the Dec 15 hang could not
  refute the firmware fix because BIOS 1.21 does not update ME and the ME
  version was unread; resolved 2026-12-27 (see the 2026-12-27 entries): the
  active CSME is already 18.1.21.2911, installed successfully on Sep 18
  before both hangs, so this is a confirmed counterexample to the threshold
  being a sufficient/permanent fix on this laptop. What did not fix it: BIOS
  1.19/1.21 alone, Ubuntu
  24.04/HWE kernels (6.14–6.17 and 7.0 still reproduce), `xe` (worse on
  some models), `i915.enable_guc=0/2` (some MTL laptops fail to boot),
  `i915.enable_dc=0` and `i915.enable_psr=0` (PSR was off for the Dec 15
  crash); disabling VT-d only reduced freeze frequency.
  **Lenovo T14 Gen 5 / T16 Gen 3 (21ML/21MM/21MN/21MQ) firmware:** BIOS 1.21
  (`N47UJ16W` = N47ET32W 1.21 + EC 1.16) is a security fix only and its
  readme requires MEFW N47RG04W (18.0.15.2515) to be applied first; it does
  not bundle ME/PCODE. Separate ME packages: `N47RG04W` = MEFW 18.0.15.2515
  (2025-03-14), `N47RG05W` = MEFW 18.1.18.2724 (2026-02-27), `N47RG06W` =
  MEFW 18.1.21.2911 (2026-08-06; includes PCODE/DCODE above and fixes
  CVE-2026-20715, CVE-2026-20708, CVE-2026-20734). N47RG05W/N47RG06W require
  BIOS N47ET28W (1.17+) and prior ME 18.0.15.2515; downgrade is not
  allowed. LVFS metadata checked 2026-12-27 offers both `1.21.2911`
  (CSME 18.1.21.2911) and `1.18.2724` (CSME 18.1.18.2724) in
  `com.lenovo.ThinkPadN47RM_v2.firmware` (Corporate ME) and
  `com.lenovo.ThinkPadN47RN_v2.firmware` (Consumer ME), with old versions
  `0.15.2515`/`0.5.2141` in the non-`_v2` components; fwupd strips the
  leading `18.` in displayed ME versions. Both newer versions meet Intel's
  18.1.18.2644 threshold; 18.1.21.2911 is the latest Lenovo package.
  Lenovo's Windows installer (`n47rg06w_v2.exe` / N47RG06W) warns to confirm
  with IT, use AC + at least 26% battery, not downgrade, and have an
  unencrypted Windows system drive. Other ThinkPad examples: P1 Gen 7
  `N48RG03W` = 18.1.18.2724 and `N48RG04W` = 18.1.21.2911 (BIOS >= N48ET32W);
  E14 Gen 6 / E16 Gen 2 / R14 Gen 6 `R2JMG18W_v2` = 18.1.21.2911. The
  tracked `i915-rc6-hold.service` forcewake hold remains an unproven
  temporary workaround with an idle-power cost; heavier fallbacks are a
  Lenovo BIOS RenderStandby/RC6 toggle if exposed, or a custom kernel
  re-adding `i915.enable_rc6` (e.g.
  [linux-okhsunrog-lts](https://github.com/okhsunrog/linux-okhsunrog-lts)),
  neither installed.
- `2026-12-27` (firmware follow-up): parsed all 160 non-system upstream
  issue-14469 comments, the Lenovo `N47RG06W`/`N47UJ16W` readmes and LVFS
  metadata; findings are folded into the research entry above and the
  PENDING items below. Only `ubuntu-thinkpad/README.md` and `README.md`
  changed; no CachyOS or system files changed (no deploy), and no firmware
  was flashed. Ubuntu's next step, the read-only ME/LVFS check, was run by
  the owner on 2026-12-27 (see the 2026-12-27 entries): the ME is already
  at the latest 18.1.21.2911, so no fwupd/Windows ME update remains.
- `2026-12-27` (evidence upload completed): the owner pushed `5ba0de7`
  (`gpu-crash/`: Nov 17 boot logs plus a 328-request, Oct 29–Dec 27 Copilot
  export) and `8fd9f5f` (`crash-logs/`: full Dec 15 incident capture, Dec 22
  kernel log, process/Edge/PCI snapshots and incident summary). Pulled
  fast-forward `db8b46c` → `8fd9f5f`; `bash sync.sh check` exited 0 and
  validated 128 tracked files, with 123/127 deployed CachyOS files matching
  live, 0 drift and 4 root-only files UNVERIFIED. The owner directed that the
  raw logs stay unredacted and the repository remain public, so the earlier
  upload/redaction instruction was resolved without redaction. The Copilot
  export records the countermeasure history (BIOS 1.18→1.19→1.21, kernel
  149→163, PSR drop-in, Edge GPU-off, RC6-hold) and its final Dec 23–27
  entries are only `recover`/`try again` with no further conclusion.
  Evidence findings are folded into the Dec 15/22/27 entries above and below.
  No CachyOS deployment was needed.
- `2026-12-27`: **ME/BIOS check completed (owner ran it on the Ubuntu
  host) — both firmwares are already the latest published.**
  `cat /sys/class/mei/mei0/fw_ver` prints `0:18.1.21.2911` (active code),
  `0:18.1.21.2911` (recovery) and `0:18.0.5.2141` (FITC — the factory
  image from N47RG02W). `fwupdmgr get-devices` shows the Intel Management
  Engine at `1.21.2911` (fwupd strips the leading `18.`) with GUID
  `ce9bfe35-6b30-4fc1-bc97-2c116f377a7d` — the
  `com.lenovo.ThinkPadN47RM_v2.firmware` **Corporate** ME component — and
  System Firmware `0.1.21` (BIOS 1.21, also latest). After
  `sudo fwupdmgr refresh --force`, `fwupdmgr get-updates` reports **No
  updates available**. Conclusion: the active CSME is **18.1.21.2911**,
  above Intel's 18.1.18.2644 threshold and equal to Lenovo's newest
  N47RG06W package; there is nothing left to flash via LVFS or Windows,
  so the CSME-update PENDING from 2026-12-27 is withdrawn as moot. The
  recovery image matching 18.1.21.2911 while FITC stays at the factory
  18.0.5.2141 shows the ME was field-updated after 2026-06-30 (the first
  1.21.2911 LVFS publication); `fwupdmgr get-history` later pinned the
  successful update to 2026-09-18 (see below). No firmware was flashed by
  this check.
- `2026-12-27`: **Counterexample to Intel's CSME >= 18.1.18.2644 fix
  threshold — this laptop hit the issue-14469 signature with the "fixed"
  CSME already installed (confirmed by fwupd history on 2026-12-27).**
  `fwupdmgr get-history` records the Corporate ME update from 18.0.15.2515
  to 18.1.21.2911 as **Success on 2026-09-18 13:09:07** — before both the
  Nov 17 and Dec 15 crashes. The exact signature (42 TLB invalidation
  timeouts, `GPU HANG: ecode 12:0:00000000`, GuC init failure) reproduced
  Dec 15 on BIOS 1.21 with `i915.enable_psr=0` and `iommu=pt`, almost
  three months after the ME update. This is a confirmed counterexample on
  this T16 Gen 3 to CSME >= 18.1.18.2644 being a sufficient/permanent fix;
  it does not disprove that the PCODE change helps other machines or
  reduces this laptop's hang frequency. The stronger remaining actions are
  posting this evidence upstream (T16 Gen 3 `21MQS3MC02`, Core Ultra 7
  165U, Meteor Lake-P `8086:7d55`, BIOS `N47ET32W` 1.21, CSME
  18.1.21.2911 Corporate, kernel 6.8.0-149/163, signature Nov 17 and
  Dec 15) and a Lenovo/IT hardware-diagnostics case.
  The proposed `i915-rc6-hold.service` guard remains the primary mitigation
  once installed and verified. Unverified
  upstream anecdotes that may reduce frequency: avoiding a sustained
  "Performance" platform profile, and `intel_pstate=passive` plus disabled
  hyper-threading (X-m7 reported ~2 months clean on unchanged firmware).
  The Dec 22 suspend-path freeze is tracked separately and, per the P1 Gen 7
  reporter, may persist even if TLB hangs stop.
- `2026-12-27`: collected the live CachyOS `home/.config/sway/config` —
  the user added LocalSend and KDE Connect autostart entries on 2026-12-27
  (15:26), so the live version is intended and is now tracked. CachyOS-only
  change; no Ubuntu deployment required.
- `2026-12-27`: **fwupd history dates the ME upgrade; counterexample is
  final.** `fwupdmgr get-history` shows Intel Management Engine, previous
  `0.15.2515` (CSME 18.0.15.2515), Update State `Success`, Last modified
  **2026-09-18 13:09:07**, target `1.21.2911` (CSME 18.1.21.2911,
  Lenovo Corporate ME, GUID `ce9bfe35-6b30-4fc1-bc97-2c116f377a7d`).
  The ME was therefore already above Intel's proposed fix threshold before
  both Nov 17 and Dec 15 hangs; the Dec 15 issue-14469 signature recurred
  almost three months after the successful update. The preceding history
  entry shows the earlier `0.5.2141` → `0.15.2515` ME stage and EC update
  were queued Sep 16; the 1.21.2911 ME transaction completed successfully
  Sep 18. Confirmed: firmware >= 18.1.18.2644 is **not a sufficient or
  permanent fix on this laptop**. The Intel PCODE hypothesis may still be
  valid for other platforms or affect frequency, but it does not resolve
  this owner's recurrence. No more firmware update is available. The same
  output records System Firmware history last modified Nov 2 with previous
  BIOS 1.18 and offered target 1.19; current BIOS 1.21 was separately
  confirmed by dmidecode as N47ET32W (release date Nov 17), so fwupd history
  does not explain the final 1.19→1.21 transition. Older 2026-09-16 history
  entries are stale/superseded, not pending: Embedded Controller
  `0.1.7`→`0.1.11` and the earlier Intel ME component (GUID `76ab0e88…`,
  `0.5.2141`→`0.15.2515`) show `Needs reboot` / "An update is in
  progress", and UEFI dbx `20230501`→`20260707` is `Failed` ("failed to run
  update on reboot: expected 20260707 and got (null)"). The currently
  attached devices report `Update State: Success` and `fwupdmgr get-updates`
  reports none; do not treat those older entries as pending updates. The
  user's follow-up
  `sudo journalctl _COMM=fwupdmgr --since "2026-12-01" --no-pager | grep
  -viE 'refresh|get-'` shows only LVFS metadata refreshes on Dec 11–27,
  no post-Dec 1 update/install invocation. dpkg/apt history starts with
  the OS image on 2026-04-22, when `intel-microcode` 3.20240813 was
  installed and upgraded the same day to **3.20260210** (Feb 2026 CPU
  microcode), with nothing newer since; both GPU hangs occurred under that
  CPU microcode. The apparent zsh `parse error near newline` preceded the
  command output, but `fwupdmgr get-history` and the journal query did run
  and returned the evidence above; it did not invalidate these results.
- `2026-12-27` (complete GPU handoff for the Ubuntu agent): **Confirmed:
  the laptop reproduces issue 14469's exact GuC TLB-timeout/GPU-HANG
  signature even though Corporate CSME 18.1.21.2911 was successfully
  installed 2026-09-18, before both Nov 17 and Dec 15 crashes.** This is a
  same-machine counterexample to the Intel `>=18.1.18.2644` threshold being
  sufficient/permanent; current fwupd reports no newer ME or BIOS update.
  Nothing was flashed during this investigation. Current research and raw
  evidence are in `gpu-crash/` and `crash-logs/`; the Dec 22 hibernate/xHCI
  freeze remains a separate, unconfirmed i915 event.
  **RC6 mitigation status:** `i915-rc6-hold.service` is only a proposed
  workaround (keep `forcewake_user` open to block RC6). Historical owner
  output from 2026-12-22 (preserved in
  `gpu-crash/copilot-investigation.json`, see the 2026-12-22 entry) shows
  the earlier single-match unit was `enabled`/`active` and both
  `rc6_residency_ms` values stayed constant over 20 s. That does not verify
  the hardened unit added in `a7d3317` (holds every matching
  `i915_forcewake_user`, fails if none), so repository `PENDING(ubuntu)`
  still asks to re-run `sudo bash ubuntu-thinkpad/apply-root-pending.sh`.
  Verify `systemctl is-active i915-rc6-hold.service` prints `active` and
  that `/sys/class/drm/card*/gt/gt*/rc6_residency_ms` are readable,
  non-empty and unchanged across 5 seconds. Stable residency confirms the
  guard is holding RC6, **not** that it prevents future hangs. It has an
  idle-power cost; disable with
  `sudo systemctl disable --now i915-rc6-hold.service` if needed.
  **Edge GPU status:** Edge's profile was confirmed GPU acceleration
  `false` on Dec 22, and isolated wrapper launches did start with GL
  disabled/no Intel rendering at startup; neither was an endurance test or
  proof of whole-system protection. A Dec 8 freeze log identified an Edge
  fence (`msedge`) before the i915 hang, making software rendering a
  reasonable app-specific precaution, not a fix for other GPU clients. The
  Dec 27 wrapper now allows hardware acceleration only when the RC6 guard
  is active; otherwise it forces `--disable-gpu` and disables accelerated
  encode/decode. Known launcher gap: the existing PWA desktop entry
  `~/.local/share/applications/msedge-mjoklplbddabcmpepnokjaffbmgbkkgg-Profile_1.desktop`
  has `Exec=/opt/microsoft/msedge/microsoft-edge ...`, bypassing the
  wrapper; Edge can also regenerate such entries with the vendor path.
  The repo still has `PENDING(ubuntu)` to install/verify the wrapper and
  both Edge desktop entries, rewrite generated `msedge-*.desktop`
  launchers through the wrapper, and restore Edge's own acceleration
  preference for Meet WebGL backgrounds. Thus the current live
  wrapper/profile/PWA state is not confirmed; if Edge's profile remains
  off or a PWA bypasses the wrapper, Meet backgrounds/hardware rendering
  will not work as intended. Do not enable Edge GPU acceleration until the
  guard is active and residency is verified. `EDGE_DISABLE_GPU=1` forces
  the software fallback even with the guard active (quit Edge first);
  `EDGE_ENABLE_GPU=1` is diagnostic-only, bypasses the guard, and is not
  recommended for routine use.
  **Other unproven ideas:** Balanced/non-Performance power profile and
  `intel_pstate=passive` plus BIOS-disabled hyper-threading are anecdotes,
  not confirmed mitigations; don't bundle them as a fix. CPU microcode
  `3.20260210` was already installed during both hangs. Newer kernels are
  not a guaranteed solution; issue 14469 remains open. Next practical work:
  verify RC6 service/residency, decide whether to test Edge with the guard,
  submit the counterexample to upstream (owner posts; no post has been
  submitted here), and escalate to Lenovo/IT for hardware diagnostics—not
  another CSME flash. The owner's `zsh: parse error near newline` appeared
  before the latest commands, but `fwupdmgr get-history` and the journal
  query both ran and returned the evidence above.
- `2026-12-28` (review pass): rechecked upstream issue 14469 (still
  opened, 160 notes, updated 2026-12-13). Fixed the remaining stale
  "exact flash date unknown" line from the 2026-12-27 ME check (it now
  points to the 2026-09-18 history result) and documented the stale,
  superseded 2026-09-16 fwupd history entries (EC/old-ME `Needs reboot`,
  failed UEFI dbx) so they are not mistaken for pending updates. Hardened
  the RC6 guard: `i915-rc6-hold.service` now holds every matching
  `i915_forcewake_user` file (the old `exec` inside the loop held only the
  first) and fails instead of sleeping when none exists;
  `apply-root-pending.sh` now refuses a missing or unreadable
  `rc6_residency_ms` check instead of falsely printing OK. No live Ubuntu
  changes were made. Collected the live CachyOS qBittorrent window layout
  so `sync.sh check` reports no drift again; the Windows backup folder was
  untouched and no torrent was resumed.
- `2026-12-28` (second review pass): reconciled the ledger with the
  historical owner output preserved in
  `gpu-crash/copilot-investigation.json` (the 2026-12-22 run showed the
  earlier RC6 unit enabled/active with both residencies stable over 20 s,
  while the hardened unit from `a7d3317` still needs deployment and
  verification). Added the generated-PWA launcher bypass and both tracked
  Edge desktop entries to the Edge PENDING commands and verification
  (`Exec=/opt/microsoft/msedge/microsoft-edge` in `msedge-*.desktop`
  bypasses the wrapper; re-check after Edge regenerates PWA entries), and
  corrected the 2026-12-15 claim that the existing local PWA used the
  wrapper. Corrected `EDGE_DISABLE_GPU=1` wording: it forces the software
  fallback when the guard is active, while an inactive guard already falls
  back to software GPU. Only the two README files changed; no CachyOS or
  live Ubuntu state was changed and no deployment is needed.
- `2026-12-29` (performance pass): replaced the remaining periodic helper
  polls and per-second forks. Shared `media-idle-inhibit.sh` is now
  event-driven via `dbus-monitor` (MPRIS Player property changes and
  `NameOwnerChanged`) plus `pactl subscribe`, with one per-user FIFO, 0.05 s
  burst coalescing, a 60-second safety refresh, a 5-second polling fallback if
  a watcher is missing or dies, `timeout 3` on external queries, and
  INT/TERM/HUP cleanup; the Ubuntu copy is byte-identical. `network-traffic.sh`
  waits through a bash self-pipe instead of forking `sleep` every second,
  caches the escaped SSID until it changes, reads wired link speed without
  `cat`, and derives the Wi-Fi channel from `iw link` frequency (calling
  `iw dev ... info` only when absent). Ubuntu `netspeed.sh` now uses bash with
  a `printf -v` `human()` formatter, self-pipe wait, pure-Bash metadata
  parsing/normalization and nmcli unescaping, cached `iw` presence, and the
  same channel derivation/fallback. Isolated 20-second runs on CachyOS:
  `network-traffic.sh` 0.65% → 0.33% of one core, `netspeed.sh` (old `/bin/sh`
  vs new bash) 1.78% → 0.34%, `media-idle-inhibit.sh` old 5-second poll
  0.76% → 0.38% including one startup refresh (0.00% steady state). Mock event
  tests, network fixture tests (SSID escaping, cache reuse, channel/`iw`
  fallback), ShellCheck, pyflakes, both Python suites (16 + 20), and JSON
  output checks pass. CachyOS live copies deployed with backup
  `~/.local/state/cachyos-config-backups/20261229-162049-5KrqvuCL`, Waybar
  reloaded, and the media-idle helper restarted: one `dbus-monitor` plus one
  `pactl subscribe` child, lock held, and the idle inhibitor held while Brave
  was Playing. Notification and audio-output fallback loops now also use bash
  self-pipe waits rather than spawning `sleep` every 5 seconds if their watcher
  exits. Ubuntu action: the PENDING bullet below (same script paths, plus
  restart the media-idle helper).
- `2026-12-29` (performance follow-up): the live review of the event-driven
  `media-idle-inhibit.sh` found it averaging ~1.7% of one core during an
  active Brave session on CachyOS (2.32M read syscalls, 2.17 MB of
  `dbus-monitor` output consumed one byte per syscall; Chromium emits bursts
  of MPRIS property changes and playerctld re-emits each one). The D-Bus
  watcher now pipes through
  `grep --line-buffered -oE 'member=(PropertiesChanged|NameOwnerChanged)'`
  so the parent reads one ~27-byte token per event, the event filter matches
  the member tokens, and cleanup sweeps the whole watcher pipeline
  (`pkill -TERM -P $$`) because `$!` only names the grep end. Measured:
  idle stays 0.00% (frozen while paused), and a 100-signal burst costs
  ~1.1 ms CPU per event including coalesced refreshes (~2,700 token bytes
  instead of ~66,000), cutting the active-session average roughly tenfold.
  The Ubuntu copy stays byte-identical; the PENDING bullet below covers it.
- `2026-12-29` (audit fixes): hardened per-user runtime paths and network
  metadata handling. Fullscreen border helpers, `focus-window.sh` (OSD ID file),
  the media-idle/move-workspace locks and both `update-all.sh` workflows now
  use `${XDG_RUNTIME_DIR:-$HOME/.cache}` with UID-suffixed lock/state names
  instead of fixed `/dev/shm` or shared `/tmp` names, preventing cross-user
  collisions and symlink truncation, and create the fallback directory when
  missing; `network-traffic.sh` moves its state/meta files under
  `$XDG_RUNTIME_DIR` with a `~/.cache` fallback, stores Wi-Fi metadata as
  NUL-delimited fields (SSIDs with `|`, quotes, backslashes or newlines no
  longer corrupt the cache), shows the real SSID from `iw link` (nmcli active
  SSID fallback with `\:`/`\\` unescaping) instead of the NetworkManager
  profile name, JSON-escapes control characters and sets `umask 077`; Ubuntu
  `netspeed.sh` no longer queries Wi-Fi tools on wired interfaces, refreshes
  cached Wi-Fi metadata immediately on an interface switch, JSON-escapes
  tabs/CRs and unescapes nmcli SSIDs correctly; `battery-full-notify.sh` no
  longer marks a docked full battery as notified (so undocking at 100% still
  notifies) and falls back to `~/.cache` instead of shared `/tmp`;
  `sway-displaylink` creates its state directory `0700` and `session.log`
  `0600` (also tightening existing loose modes). CachyOS live copies deployed
  and Waybar restarted; shellcheck, pyflakes and both unit suites (16 + 20)
  pass. Also collected the current live qBittorrent window layout. Ubuntu
  action: the deploy PENDING below; Sway helpers and `sway-displaylink` take
  effect on the next session/login.
- `2026-12-30` (CachyOS memory-tuning classification): `53f4536` is
  CachyOS-only — `system/etc/tmpfiles.d/99-memory-tuning.conf` sets THP
  `madvise` and enables KSM, `systemd-oomd` was enabled and verified active,
  and the root `README.md` records the audit. KSM is documented as inert for
  browser/Electron workloads (no process marks VMAs `MADV_MERGEABLE`;
  `full_scans` stays 0 while ksmd sleeps at 0% CPU) and is kept for opt-in
  workloads such as QEMU/KVM. After the owner closed the ~3 GiB Brave renderer
  tab, CachyOS available memory rose from 0.66 GiB to ~2.7 GiB, memory PSI
  fell to 0.00, and zram data dropped from 2.7 GiB to 1.4 GiB. No Ubuntu
  deployment required.
- `2026-12-30` (CachyOS shell/helper startup pass): CachyOS-only
  `home/.zshrc` changes remove the eager `pacman -Qtdq` alias expansion while
  sourcing `/usr/share/cachyos-zsh-config/cachyos-config.zsh` (~0.31 s per
  shell), unalias the distro `cleanup` alias so the tracked `cleanup` function
  is active, drop the duplicate `~/.p10k.zsh` source, and gate the fastfetch
  banner on a TTY (`[[ -t 1 ]]`); non-TTY `zsh -i -c exit` dropped 0.521 s →
  0.210 s (0.977 s → 0.210 s with real fastfetch), while interactive terminals
  still display the banner. CachyOS-only `home/.config/waybar/scripts/network-traffic.sh`
  loads metadata/state once into memory, caches route parsing until
  `/proc/net/route` changes, checks the parent PID cheaply between exact
  30-tick checks, and caches the wireless flag; output is byte-identical and
  the 1 s cadence / 15 s metadata refresh are unchanged (~0.81 ms → ~0.55 ms
  per tick, live 0.150% of one core over 60 s). Deployed with backup
  `~/.local/state/cachyos-config-backups/20261230-122656-JuGHYe66`, Waybar
  reloaded, `sync.sh check` green. Ubuntu uses its own `.zshrc` and
  `netspeed.sh`, so no Ubuntu deployment or new PENDING item is required.
- `2026-12-30` (CachyOS update-widget fast click): CachyOS-only
  `home/.config/waybar/scripts/check-updates.sh` now writes an atomic snapshot
  (`~/.local/state/waybar-updates/snapshot`) with timestamp,
  repository/AUR/Flatpak/devel counts, Flatpak availability and pending
  package list; `update-all.sh` renders it immediately and prompts for sudo
  before any network queries (~3.5 s of `checkupdates`/`paru`/`flatpak`
  checks previously ran before the prompt). Missing or malformed snapshots
  still prompt immediately and let Paru show the live plan; snapshots older
  than 2 hours warn; `--dry-run` and post-upgrade counts stay live, and
  notification/package-state behavior is unchanged. Deployed with backup
  `~/.local/state/cachyos-config-backups/20261230-124356-qaTDVJ`, the real
  checker created the snapshot, and `sync.sh check` is green. Ubuntu has its
  own `update-all.sh` and `updates.sh`, so no Ubuntu deployment or PENDING
  item is required.
- `2026-12-30` (Waybar update regression coverage): moved the CachyOS
  update-widget fast-path tests into the tracked
  `tests/test_waybar_updates.py` unittest suite (7 tests), adding read-only
  Paru query filtering coverage, portable temp directories, and root-safe
  unprivileged execution for the CI container. `.github/workflows/check.yml`
  now installs `jq`, runs the new suite, and includes it in Pyflakes; the
  root README documents all three suites. No Ubuntu deployment or new
  PENDING item is required; Ubuntu's own `update-all.sh`/`updates.sh` and
  tests are unchanged.
- PENDING(ubuntu): **deploy the 2026-12-29 script fixes** — from the repository
  root install the changed user files:
  `install -m 0755 ubuntu-thinkpad/.local/bin/sway-displaylink "$HOME/.local/bin/sway-displaylink"`,
  `install -m 0755 ubuntu-thinkpad/.config/waybar/scripts/netspeed.sh "$HOME/.config/waybar/scripts/netspeed.sh"`,
  `install -m 0755 ubuntu-thinkpad/.config/waybar/scripts/audio-output.sh "$HOME/.config/waybar/scripts/audio-output.sh"`,
  `install -m 0755 ubuntu-thinkpad/.config/waybar/scripts/notifications.sh "$HOME/.config/waybar/scripts/notifications.sh"`,
  `install -m 0755 ubuntu-thinkpad/.config/waybar/scripts/sway-browser-fullscreen.sh "$HOME/.config/waybar/scripts/sway-browser-fullscreen.sh"`,
  `install -m 0755 ubuntu-thinkpad/.config/waybar/scripts/update-all.sh "$HOME/.config/waybar/scripts/update-all.sh"`,
  `install -m 0755 ubuntu-thinkpad/.config/sway/scripts/battery-full-notify.sh "$HOME/.config/sway/scripts/battery-full-notify.sh"`,
  `install -m 0755 ubuntu-thinkpad/.config/sway/scripts/focus-window.sh "$HOME/.config/sway/scripts/focus-window.sh"`,
  `install -m 0755 ubuntu-thinkpad/.config/sway/scripts/media-idle-inhibit.sh "$HOME/.config/sway/scripts/media-idle-inhibit.sh"` and
  `install -m 0755 ubuntu-thinkpad/.config/sway/scripts/move-container-workspace.sh "$HOME/.config/sway/scripts/move-container-workspace.sh"`.
  Restart Waybar (SIGUSR2) and start a new Sway session (or restart the Sway
  helpers) for the new lock paths; the next login applies `sway-displaylink`.
  Verify `stat -c '%a %n' "$HOME/.local/state/sway-displaylink-debug" "$HOME/.local/state/sway-displaylink-debug/session.log"`
  prints `700` and `600`. The same `netspeed.sh` and `media-idle-inhibit.sh`
  paths include the performance rewrites above; after installing them, reload
  the Waybar module process (`pkill -USR2 -x waybar`) and restart the
  media-idle helper separately because Sway `exec` does not rerun on reload:
  `pkill -f '[m]edia-idle-inhibit\.sh' || true; sleep 0.5; swaymsg exec "$HOME/.config/sway/scripts/media-idle-inhibit.sh"`.
  Verify `pgrep -af 'media-idle-inhibit\.sh'` shows one helper with one
  `dbus-monitor`, one `grep --line-buffered -oE member=(PropertiesChanged|NameOwnerChanged)`
  filter and one `pactl subscribe` child (the grep consumes
  `dbus-monitor`'s pipe and writes the event FIFO), `systemd-inhibit --list`
  shows `sway-media-idle` while playback is active and clears it when stopped,
  and `timeout 2 "$HOME/.config/waybar/scripts/netspeed.sh" | head -n 1 | python3 -m json.tool >/dev/null`
  exits 0 (valid JSON). Verify `pgrep -af 'waybar/scripts/audio-output.sh'`
  shows one persistent emitter with a `pactl subscribe` child and
  `pgrep -af 'waybar/scripts/notifications.sh'` shows one persistent emitter
  with a `dbus-monitor` child (both shared emitters also gained self-pipe
  fallback waits in `822c5d3`, so they no longer fork `sleep` when a watcher
  exits). Added 2026-12-29; updated for the grep filter the same day and for
  the shared emitter installs on 2026-12-30. The `notifications.sh` copied
  here also carries the 2026-12-30 token-stream compression (one
  `grep --line-buffered -oE 'interface=(org\.freedesktop\.Notifications|fr\.emersion\.Mako); member=[A-Za-z]+'`
  child between `dbus-monitor` and the shell loop; verify a single
  `dbus-monitor` + single `grep` pair and no orphaned `dbus-monitor` after a
  Waybar reload).
- `2026-12-20` (second pass): Waybar performance/parity pass. Shared
  `audio-output.sh` is now a continuous emitter: initial JSON line, updates
  on `pactl subscribe` sink/card/server events (description/port changes
  only), 30-second safety refresh, and a polling fallback if subscribe dies;
  output is byte-identical to the old script on the CachyOS host. Ubuntu's
  `custom/memory` and `custom/disk` were replaced by Waybar's built-in
  `memory` and `disk` modules with the CachyOS format/states/tooltips; the
  `memory.sh` and `disk.sh` scripts are deleted and the CSS warning/critical
  selectors renamed to `#memory`/`#disk`. A follow-up check found Waybar
  burning ~10% of one core because infinite CSS pulse animations force a
  full bar redraw every frame (`#memory.warning` was active at 81-86%
  memory). Warning-level states (`#battery.warning`, `#cpu.warning`,
  `#memory.warning`, `#disk.warning`, Ubuntu's `#temperature.warning`) and
  `#battery.full` now use solid colors instead of infinite animations;
  critical/danger, pending-updates and notification pulses are unchanged.
  Unused `pulse-warning`/`pulse-full` keyframes and Ubuntu's dead `blink`
  animation were removed; live Waybar CPU dropped from ~10.0% to ~1.45% of
  one core. A further check found the notifications poll was the next largest
  helper cost (`makoctl list` ~15.8 ms + `jq` ~14.1 ms every 5 s ≈ 0.6% of
  one core), so `custom/notifications` is now a continuous emitter
  (`notifications.sh`) following mako's D-Bus traffic (Notify/close/restore
  and `fr.emersion.Mako` control calls, ignoring its own ListNotifications),
  with 30 s safety refresh and 5 s polling fallback; live Waybar plus helpers
  measured ~1.1% of one core over 20 s. Ubuntu action: deploy the Waybar
  files and reload Waybar as in the PENDING bullet below (and deploy the
  optimized `netspeed.sh` from the entry above).
- `2026-12-20`: CachyOS `netspeed.sh` parity pass (Ubuntu-only path). The
  ThinkPad helper now reads the default route/gateway from `/proc/net/route`
  and parses `iw link`/`iw dev info` in pure shell, removing per-second
  `ip`/`awk`/`cat` forks; the IPv4 address refreshes only on interface
  change or every 30 s, and byte counters use `read` instead of `cat`.
  Tooltip fields match the old script; shellcheck, pyflakes and both test
  suites pass. Measured CPU on the CachyOS host running the script:
  0.72 s → 0.20 s per 10 s wall (7% → 2% of one core). Ubuntu action on
  next pull: deploy `ubuntu-thinkpad/.config/waybar/scripts/netspeed.sh`
  (`install -m 0755 ubuntu-thinkpad/.config/waybar/scripts/netspeed.sh
  ~/.config/waybar/scripts/netspeed.sh`; Waybar picks it up on next module
  restart). Do not use `bash sync.sh deploy` on Ubuntu: it refuses there
  because `home/` and `system/` are CachyOS live paths.
- `2026-12-17`: pulled `bbdbcd2` (Ubuntu-only paths: `.local/bin/microsoft-edge` wrapper, `microsoft-edge-stable` frame-drop flags, ledger). No-impact from CachyOS; shellcheck/pyflakes clean and both test suites pass locally on CachyOS (16 + 20). On CachyOS the daily pass collected the live qBittorrent peer-list column state (`8379040`) and cleared the regrown 2.2 GB paru clone cache after confirming paru/makepkg idle — no Ubuntu deployment required.
- `2026-12-15`: pulled through `935b80b` (handoff documentation only).
  The Dec 8 Intel hang recurred on BIOS 1.21 with PSR already off and
  the latest offered Jammy HWE kernel and firmware. The first forcewake
  timeout preceded the Edge fence timeout by 20 seconds; GT0 stopped
  responding, the rcs0 heartbeat stopped, and GuC reinitialization failed
  during recovery. This identifies a graphics driver/device hang, not
  which component triggered it. No kernel or firmware parameters changed.
  The Dec 15 raw crash logs were later tracked under `crash-logs/` (added
  2026-12-27 at the owner's direction).
- APT restart safety, `2026-12-14`: the user D-Bus service was stopped
  during the old per-service restart flow, immediately before the session
  ended. The updater now automatically restarts only affected Tracker
  indexers with no stop dependencies. D-Bus, the desktop, portals, audio,
  VPN, system units and unclassified services are report-only; there are
  no per-service prompts. The APT `needrestart` hook is also report-only
  for upgrade and autoremove in this workflow.
- APT widget follow-up, `2026-12-14`: installed an updater preflight fix
  for the widget's concurrent read-only APT poll. Actual APT upgrades
  and the DPKG lock still block the workflow. The updater now releases
  its own lock before the terminal's close prompt. Verified 19 updater
  tests and a live dry-run during a widget poll; no packages were installed.
- Last full sync: `2026-12-14`; Ubuntu fast-forwarded from `28412f6` to
  `187c99e`. Deployed the Waybar workspace icon rule and both APT widget
  scripts. Workspace icons now use the app class for editors and file
  managers even when their titles contain “Simulink.” The MATLAB-specific
  rule remains. Kept only one tooltip timestamp and moved the updater
  preflight before its own APT simulation. An idle PackageKit daemon no
  longer blocks the workflow; the DPKG lock and competing APT processes
  are still checked. The real dry-run and all 33 Ubuntu tests passed;
  no packages were installed. One Waybar process is live, and before/after
  screenshots confirmed the bar settles at 1920×19. `sync.sh check` still
  reports 66 of 74 paths matching with the previously documented exceptions.
  CachyOS network, qBittorrent, system findings and CI changes required no
  Ubuntu deployment. Kept Pinta because no `swappy` candidate is listed;
  did not publish local OBS or pavucontrol state. The running Sway session
  still needs a fresh login to load the Dec 11 fix.
- Previous full sync: `2026-12-11`; Ubuntu fast-forwarded from `0fb71a0` to
  `55843cf`. Deployed the Ubuntu activity overview, media idle inhibitor,
  Simulink tile helper, Waybar config/CSS and audio/disk/network/APT scripts,
  and Sway launcher. Waybar reloaded in place with one process; before/after
  screenshots confirmed the bar retained its compact size and the 800 ms
  tooltip build was kept. The media idle and Simulink workers were restarted
  without duplicates. The updater was tested in dry-run mode only. All 29
  Ubuntu tests passed.
- Ubuntu adaptations in this sync: the Sway launcher prunes captures without
  modifying the arguments passed to Sway. The APT tooltip escapes markup in
  the script only; Waybar no longer escapes the same output a second time.
  CachyOS-only packages, system policy and CI changes were not installed on
  Ubuntu. The local `SUMO_HOME` export was preserved. The older privileged
  battery helper, missing system drop-ins and root-only Micro files remain
  pending interactive sudo. In particular, the resolver was not restarted or
  changed during VPN diagnosis. Chrony was synchronized at verification.
  `sync.sh check`: 66 of 74 paths match, with only those documented exceptions.
- Agent protocol + drift check: `2026-12-10`; CachyOS added live-drift
  detection to `sync.sh check` (compares this host's `ubuntu-thinkpad/` tree
  against live `$HOME` and `/` paths) and standardized the PENDING bullets
  below. Ubuntu action on next pull: run `bash sync.sh check`, resolve any
  reported drift, then work the `PENDING(ubuntu)` items when sudo or physical
  access is available. The CachyOS-only Shelly/qBittorrent refresh in
  `9009e2f` has no Ubuntu impact.
- Audit fixes: `2026-12-10`; the Ubuntu tree now pads netspeed signal/rates
  to fixed width in `netspeed.sh` and prunes DisplayLink crash captures to
  the newest 10 in `sway-displaylink`. Both files were deployed on
  `2026-12-11`; the launcher change takes effect when Sway starts.
  `sync.sh check` also compares executable modes now. The CachyOS
  network-module padding has its own equivalent here; nothing else to deploy.
- Audit fixes 2: `2026-12-10`; both Waybar configs now carry worst-case
  `min-length` on right-cluster modules. The later compact-layout revert
  superseded those settings before Ubuntu deployment.
  An LLMNR-off resolved drop-in is now tracked on both hosts; see the two
  PENDING items below. CachyOS udev io-scheduler warnings from the
  2026-12-04 boot predate the TEST-guarded rule and need no Ubuntu action.
- Tooltip hover delay: the shared Waybar patch now requires a minimum
  continuous hover time before a tooltip may open, set by the top-level
  `tooltip-delay` (800 ms) in the tracked bar config. CachyOS installed and
  verified the rebuilt 0.16.0 binary on `2026-12-08`: no tooltip at 615 ms,
  open at 1.1 s and still open after 2 s, a 250 ms pass-over leaves it closed,
  moving into the tooltip keeps it open, and clicking the tooltip or its
  module dismisses it. Ubuntu rebuilt 0.16.0 from the updated patch on
  `2026-12-09`, deployed the 800 ms config, and restarted the single live
  Waybar process. The Waybar, Hyprland and utils suites passed; a fresh full
  Meson run only reports the gtk-layer-shell subproject's intentionally
  disabled-test placeholder as a failure. The live binary SHA-256 is
  `8c3abc6915af155926796e35a4633311dcb97ce238f2cabc667a7245dcba74f4`.
- Ubuntu clock check: the system clock was about 71 seconds slow and Chrony
  was never synchronized. The five configured corporate/VPN NTP servers all
  had zero reachability, while public NTP worked and confirmed the offset.
  `systemd-timesyncd` is correctly masked because Chrony is the active NTP
  client. The tracked fallback source
  `system/etc/chrony/sources.d/ubuntu-public-fallback.sources` is installed
  on Ubuntu, but the corporate Ansible-managed `/etc/chrony/chrony.conf` omitted
  the normal `sourcedir /etc/chrony/sources.d` directive, so the file was
  initially invisible to Chrony. Add that include idempotently and restart
  Chrony before forcing a step:
  `sudo install -o root -g root -m 0644
  ubuntu-thinkpad/system/etc/chrony/sources.d/ubuntu-public-fallback.sources
  /etc/chrony/sources.d/ubuntu-public-fallback.sources`;
  `sudo sh -c 'grep -qxF "sourcedir /etc/chrony/sources.d"
  /etc/chrony/chrony.conf || printf "\nsourcedir /etc/chrony/sources.d\n" >>
  /etc/chrony/chrony.conf'`, then
  `sudo systemctl restart chrony && sudo chronyc makestep`. Verify with
  `chronyc sources -v`, `chronyc tracking` and `timedatectl`. The managed
  main config may remove this include on a later corporate Ansible run.
- PENDING(ubuntu, verify): after each corporate Ansible run, re-check Chrony — `chronyc sources` must still list the public fallback NTP source and `timedatectl` must show the clock synchronized; if Ansible dropped the `sourcedir` include, re-add it as described above. Added 2026-12-10.
- Applied from the pull: stock Sway now uses the playback-aware media idle
  inhibitor; browser fullscreen alone no longer inhibits idle. The continuous
  calendar, 5-second audio-output poll, one-pass `focus-window.sh`, expanded
  battery-full check and the optimized audio/calendar implementations are live.
  The old live `clock.sh` was removed because `calendar-belgium.py` is now
  continuous.
- User config on disk: the tracked files under `ubuntu-thinkpad/.config` and
  `ubuntu-thinkpad/.local` match their live counterparts. The deliberate
  difference in `.zshrc` is listed above; `sync.sh check` reports it.
- Live daemons: Waybar, `swayidle`, `media-idle-inhibit.sh` and the
  `battery-full-notify.sh` worker are each running as single user processes.
  `swayidle` has logind support and still uses 3600/3900-second timeouts.
  A silent non-MPRIS playback test on `2026-12-11` confirmed the live media
  worker holds the idle inhibitor while playing and releases it on stop.
- MPRIS idle inhibit: verified on `2026-12-22` with a test player. The
  inhibitor was held while Playing and released on Paused with its audio
  stream still open.
- PENDING(ubuntu): updated battery-suspend helper and its `--check` —
  installed by `apply-root-pending.sh` (above). Added 2026-12-08.
- Previously applied to Ubuntu: rebuilt Waybar 0.16.0 from the updated
  `patches/waybar-hover-tooltips.patch.gz`, installed it at
  `/home/ABO4198/.local/bin/waybar`, and restarted Waybar. Clicking the tooltip
  dismisses it; clicking an owning module also dismisses it without consuming
  the module's press, and leaving/re-entering allows the tooltip to open again.
  All three Waybar test suites passed.
- Tooltip parity audit: all shared CachyOS tooltip headings now use the same
  emoji or dynamic `{icon}` prefix on Ubuntu. Ported compatible calendar,
  media, thermal, CPU, memory, disk, network, audio, microphone, brightness,
  battery, update, idle-inhibitor, power and notification tooltips while
  preserving Ubuntu sensor paths, APT wording, Wi-Fi metadata and actions.
  The existing `monospace` font declaration remains in place: an attempted
  global `Noto Color Emoji` fallback changed overall module geometry, so it was
  reverted after a full-bar screenshot check. GTK already resolves Noto emoji
  glyph fallback without overriding the bar font.
- Cross-host feature audit: every CachyOS Sway binding key is present on Ubuntu,
  and every portable Waybar module has either the same module or an explicitly
  listed Ubuntu equivalent (`custom/network` → `custom/netspeed`,
  `custom/calendar` → `custom/clock`, and custom memory/disk widgets). The only
  differently named Waybar helper scripts are intentional replacements for the
  CachyOS AUR/package/network implementations.
- Background polling optimization: on CachyOS the calendar now runs as one
  continuous process and rebuilds its tooltip once a minute, `custom/audio-output`
  polls every 5 seconds using `pactl -f json`, and the media idle helper queries
  all MPRIS players in one `playerctl` call before checking PipeWire. Measured
  live: Waybar's process tree fell from about 20% to about 14% of one core and
  the media daemon from about 3.2% to about 1.2%. The optimized media daemon
  held and released the inhibitor for a non-MPRIS test stream.
- CachyOS live verification: `swayidle` restarted with 3600/3900. The media
  daemon held the idle inhibitor during Brave playback and swayidle logged
  `Not enabling timeouts: idle inhibitor found`. Pausing released it, resuming
  held it again; a non-MPRIS audio test also held and then released the
  inhibitor. The paused-browser sink staying RUNNING is why MPRIS status takes
  precedence over sink state.
- CachyOS re-verification after the silent-playback fix: playback held the
  inhibitor, pausing released it, and resuming held it again; the live script
  matches the repository.
- Live Waybar: the click-dismiss patched 0.16.0 binary is running with SHA-256
  `8c3abc6915af155926796e35a4633311dcb97ce238f2cabc667a7245dcba74f4`;
  config, style and scripts match the repository. The calendar is now one
  continuous Python process and the audio-output script polls every 5 seconds.
- Forced logout on `2026-12-11`: stock Sway segfaulted in
  `unmanaged_handle_unmap` while destroying an unmanaged XWayland scene node.
  The next graphical session started without a reboot. No VPN event was
  established as the trigger; the GlobalProtect client and settings were
  untouched. The cumulative XWayland lifetime patch now also clears the
  unmanaged scene pointer and detaches its geometry listener on node
  destruction. The rebuilt Sway passed config validation and an isolated
  XWayland test with 12 popup map/move/unmap cycles. Build ID
  `7cbc07ccd6d5a8a44c31fcb339206629d273c5a2` is installed in the private
  prefix. The previous binary was backed up locally. Future crash captures
  include process mappings to resolve private-loader frames.
- `2026-12-15`: `swaymsg -t get_version` confirmed the Dec 11 Sway build
  is running. The Intel hang below is separate from XWayland teardown.
- Freeze investigation on `2026-12-08`: the prior graphical boot stopped
  recording at 11:06:34, Sway's debugger capture ended at 11:05:47 without a
  compositor signal or assertion backtrace, and the new kernel boot began at
  11:11. The protected kernel log confirms this was an i915 hardware hang,
  not a SwayFX/SceneFX teardown crash: forcewake and GuC failures began at
  11:03:40, an i915 fence named `msedge[1398285]` at 11:04:00, and the driver
  logged `GPU HANG`, a soft lockup and failed GuC reinitialization. Ubuntu is
  already on its newest offered 6.8.0-149 HWE kernel and firmware, with
  `i915.enable_psr=0` active. BIOS 1.21 is confirmed active on `2026-12-11`;
  the logout above is not evidence of another GPU freeze. No boot, kernel or
  firmware settings were changed. Temperatures reached 99–103 °C under load
  during diagnosis, but no link to the Dec 8 GPU hang was established.
- Edge mitigation, `2026-12-15`: the captured Edge parent lacked
  `--disable-gpu`; the replacement GPU process had already recorded three
  crashes when it reported GL disabled. After reboot the live browser was
  again using Intel rendering. Both user commands, the Sway shortcut and
  both Edge desktop IDs now use the wrapper, which disables GPU rendering
  and accelerated video encode/decode. The existing local PWA did **not**:
  its `msedge-mjoklplbddabcmpepnokjaffbmgbkkgg-Profile_1.desktop` entry
  still executed `/opt/microsoft/msedge/microsoft-edge` directly (found in
  the 2026-12-28 review), and Edge may regenerate PWA entries with the
  vendor path; the Edge PENDING item covers rewriting and checking them.
  `EDGE_ENABLE_GPU=1` bypasses only the wrapper flags. In isolated Wayland
  sessions both the wrapper and Edge's persistent graphics preference
  independently started Edge with GL disabled, zero recent GPU crashes and
  no observed Intel rendering/video work at startup. This was not a Meet
  endurance test or an i915 driver fix.
- Edge graphics acceleration: confirmed off on `2026-12-22` (profile
  preference `false`, running GPU process has `--use-gl=disabled`). The
  2026-12-27 entry below supersedes the keep-it-off policy now that Meet
  backgrounds require WebGL2 and the wrapper can gate GPU use on the RC6
  guard.
- `2026-12-27`: Google Meet background blur/effects failed because the Edge
  wrapper forced `--disable-gpu` (WebGL2 unavailable). The tracked wrapper
  now uses hardware acceleration only while `i915-rc6-hold.service` is
  active; when the guard is absent/inactive it keeps the software-GPU flags
  (`--disable-gpu --disable-accelerated-video-decode
  --disable-accelerated-video-encode`). `EDGE_DISABLE_GPU=1` forces software
  rendering even if the guard is active, `EDGE_ENABLE_GPU=1` forces hardware
  rendering for a one-off diagnostic even without the guard, and the visible
  desktop entry is again named plain "Microsoft Edge". Turning off Edge's
  own "Use graphics acceleration when available" setting still overrides the
  wrapper, so that profile setting must be enabled too. This is not proof
  that the RC6 workaround eliminates the i915 hang; leave the IT escalation
  pending and treat any recurrence as a driver/device issue.
- PENDING(ubuntu): **restore Edge hardware acceleration for Google Meet
  backgrounds** — from the repository root, first ensure the RC6 guard is
  active and actually holding the GPU out of RC6:
  `systemctl is-active --quiet i915-rc6-hold.service || sudo bash ubuntu-thinkpad/apply-root-pending.sh`,
  then verify `systemctl is-active i915-rc6-hold.service` prints `active` and
  `a=$(cat /sys/class/drm/card*/gt/gt*/rc6_residency_ms); sleep 5; b=$(cat /sys/class/drm/card*/gt/gt*/rc6_residency_ms); printf '%s -> %s\n' "$a" "$b"`
  shows identical non-empty values 5 seconds apart. Install the updated
  wrapper and both Edge desktop entries:
  `install -m 0755 ubuntu-thinkpad/.local/bin/microsoft-edge-stable "$HOME/.local/bin/microsoft-edge-stable"`,
  `install -m 0644 ubuntu-thinkpad/.local/share/applications/microsoft-edge.desktop "$HOME/.local/share/applications/microsoft-edge.desktop"`
  and
  `install -m 0644 ubuntu-thinkpad/.local/share/applications/com.microsoft.Edge.desktop "$HOME/.local/share/applications/com.microsoft.Edge.desktop"`.
  Rewrite generated PWA launchers that call the vendor binary directly (for
  example `msedge-mjoklplbddabcmpepnokjaffbmgbkkgg-Profile_1.desktop` had
  `Exec=/opt/microsoft/msedge/microsoft-edge "--profile-directory=Profile 1" ...`):
  `for f in "$HOME"/.local/share/applications/msedge-*.desktop; do [ -e "$f" ] || continue; sed -i -E 's#^Exec=/(opt/microsoft/msedge/(microsoft-edge|msedge)|usr/bin/microsoft-edge(-stable)?)( |$)#Exec='"$HOME"'/.local/bin/microsoft-edge-stable\4#' "$f"; done`.
  Verify no Edge desktop file still bypasses the wrapper:
  `find "$HOME/.local/share/applications" "$HOME/.config/autostart" -name '*.desktop' -exec grep -lE '^Exec=(/opt/microsoft/msedge/|/usr/bin/microsoft-edge)' {} + 2>/dev/null`
  must print nothing, and for any `msedge-*.desktop` entries,
  `grep -H '^Exec=' "$HOME"/.local/share/applications/msedge-*.desktop`
  must show `$HOME/.local/bin/microsoft-edge-stable` (re-run the rewrite and
  checks after Edge updates or PWA creation, since Edge may regenerate direct
  vendor entries). Fully quit Edge including PWAs, open
  `edge://settings/system`, enable "Use graphics acceleration when
  available", and Restart. Confirm
  `jq -r '.hardware_acceleration_mode.enabled' "$HOME/.config/microsoft-edge/Local State"`
  prints `true`. Launch Edge via Super+Shift+B; in `edge://gpu`
  WebGL2 must be hardware accelerated, `ps -eo args | grep -- '--type=gpu-process' | grep -i '[e]dge' | grep -E -- '--disable-gpu|--use-gl=disabled'`
  must print nothing, and Meet
  (Settings → Backgrounds and effects → Blur or upload a background) must
  show a live preview. If the guard is inactive the wrapper intentionally
  falls back to the software GPU (WebGL2 unavailable, so Meet backgrounds
  will not work). To force that software fallback while the guard is
  active, quit Edge and launch
  `EDGE_DISABLE_GPU=1 "$HOME/.local/bin/microsoft-edge-stable"` (turning
  Edge's system setting off also overrides the wrapper). If a freeze recurs,
  keep `sudo journalctl -k -b -1` locally with sudo, retain the log for
  diagnosis, and continue via the RC6-service verification and IT escalation
  PENDING items in this ledger. Added 2026-12-27; updated 2026-12-28.
- PENDING(ubuntu): **escalate the GPU freeze to IT / Lenovo support with the
  counterexample evidence** — give IT the exact ThinkPad model (T16 Gen 3
  `21MQS3MC02`, Core Ultra 7 165U, Meteor Lake-P `8086:7d55`), BIOS
  `N47ET32W` (1.21) and CSME 18.1.21.2911 (Corporate, GUID
  `ce9bfe35-6b30-4fc1-bc97-2c116f377a7d`) — **both already the latest
  published** — plus the tracked crash logs showing the issue-14469
  signature reproducing on Dec 15 despite the fixed CSME. Ask for
  hardware diagnostics and, optionally, a Lenovo support case
  referencing upstream
  [i915 issue 14469](https://gitlab.freedesktop.org/drm/i915/kernel/-/issues/14469)
  (still open); there is no newer firmware to request. Also decide with
  the owner whether to post the counterexample comment upstream (the
  CachyOS agent can draft it; the owner posts it). Explain that
  `i915-rc6-hold.service` is only a temporary RC6-blocking workaround
  with an idle-power cost; a custom kernel re-adding `i915.enable_rc6`
  is a heavier fallback. Do not share LUKS/TPM/disk passphrases; raw
  crash logs are tracked in `crash-logs/` and `gpu-crash/`. Added
  2026-12-15; updated 2026-12-27.
- Live idle handling: `swayidle` is running with a 3600-second lock timeout and
  a 3900-second display-power timeout.
- Verified system files: the Wi-Fi dispatcher and suspend-then-hibernate
  systemd drop-in match the repository. The battery helper replacement is
  tracked as a PENDING(ubuntu) item above.
- Active compositor: stock Sway 1.12 is live; the SwayFX/SceneFX path is no
  longer used.
- PENDING(ubuntu): root Micro config (see the Micro section below) —
  installed by `apply-root-pending.sh` (above). Added 2026-12-08.
- PENDING(ubuntu): LLMNR-off drop-in — installed by
  `apply-root-pending.sh` (above) without restarting `resolved`, so it applies
  at the next boot; then verify `resolvectl llmnr` (Global: no). Added
  2026-12-10.
- CachyOS audit deploys completed: `2026-12-10`; the LLMNR-off and journald-cap drop-ins were installed via polkit and verified (`resolvectl llmnr` reports Global: no; journal at 49.5M under the new cap). Root Micro files and the Snapper config were hash-verified identical to the repository (all Snapper cleanup keys remain "no"). `/boot/limine.conf` was inspected and intentionally left untracked — limine-snapper-sync regenerates it with 200 snapshot entries on every transaction (369 KB), so its durable settings are recorded in `../README.md` instead of versioning the generated file.
- TPM2 unlock enrolled and reboot verified (2026-12-31 21:15 boot) —
  `/dev/disk/by-uuid/6f883926-63cf-42ec-90a3-8e194840b2d0` has keyslot 1
  with token 0 `systemd-tpm2` (`tpm2-hash-pcrs: 7`, `tpm2-pcr-bank: sha256`,
  `tpm2-pin: true`, `tpm2-srk: true`, `tpm2-salt: true`,
  `tpm2-argon2id: true`, `Keyslot: 1`), enrolled with
  `sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7
  --tpm2-with-pin=yes /dev/disk/by-uuid/6f883926-63cf-42ec-90a3-8e194840b2d0`
  while Secure Boot was enabled. Keyslot 0 remains the argon2id passphrase and
  `sudo cryptsetup open --test-passphrase --key-slot 0 "$LUKS"` completed
  successfully. Reboot verification passed on boot ID
  `3c7c5218c5664ef9899bdad534961f8b` at 21:15:20 CET: Secure Boot `enabled
  (user)`, Setup Mode Disabled, Vendor Keys microsoft; user reported the TPM
  PIN prompt rather than the full LUKS passphrase; `systemd-cryptsetup@…`
  started 21:15:21 and finished 21:15:27 with `Result=success
  ExecMainStatus=0`; the post-update `limine-snapper-sync` config hash booted
  clean under Secure Boot with no panic. Boot total 19.089 s (initrd 6.919 s,
  userspace graphical target 3.530 s). Do not remove keyslot 0. If a bare TPM2
  token is ever present, remove it with
  `sudo systemd-cryptenroll --wipe-slot=tpm2 /dev/disk/by-uuid/6f883926-63cf-42ec-90a3-8e194840b2d0`.
  Added 2026-12-10; corrected 2026-12-30 after the safety review; enrolled
  and reboot verified 2026-12-31.
- Audit 7: `2026-12-10`; hibernate chain verified intact without rebooting
  (12G swapfile, `map-swapfile` resume offset 3337964 matches the kernel
  cmdline exactly) and the last Btrfs scrub finished clean. Limine
  `default_entry: 2` verified correct (1-based, counts the `/+CachyOS`
  directory, so it selects linux-cachyos-rc; `remember_last_entry` also
  takes precedence). Dead Waybar CSS selectors for modules not present on
  each host were removed from both stylesheets (launch-tested, bar
  unchanged). No Ubuntu deployment beyond pulling.
- DNS-over-TLS: deliberately not deployed to Ubuntu (`2026-12-22`). The
  global setting would also apply to the corporate VPN's DNS servers, which
  GlobalProtect owns. The tracked drop-in will show as missing in drift checks.
- PENDING(ubuntu, deferred): journald 256 MB cap. Not deployed while the GPU
  freeze is open: the journal is about 1.9 GB and the cap would discard the
  freeze history. Deploy after the RC6 workaround has held for two weeks.
  Added 2026-12-10, deferred 2026-12-22.
- `video` group: confirmed on `2026-12-22`, so `sg video` works at resume.
- Waybar `2026-12-20` changes: live on Ubuntu since `2026-12-22`. Bar checked
  by screenshot; the audio and notification emitters each run once with their
  `pactl`/`dbus-monitor` child; `memory.sh`/`disk.sh` removed.
- Audit 4: `2026-12-10`; CachyOS `update-all.sh --dry-run` smoke-tested end-to-end clean (0 updates, kernel matches, no reboot needed), firmware reports no updates, outputs/fonts/login stack verified, and the Ubuntu brightness queue worker and simulink-tile-fix were reviewed without changes. No Ubuntu deployment required beyond the PENDING items above.
- Waybar compactness revert: `2026-12-10`; the user rejected the audit's padding/`min-length` Waybar changes as too wide and asked for the compact layout back. Both trees are restored to the pre-audit Waybar state (`6a1ee3e`): network `min-length`/`max-length: 47`, unpadded `network-traffic.sh`, original Ubuntu `netspeed.sh` and configs, no `tnum` CSS. Ubuntu action: pull this revert and do not deploy the padded versions from `01e4319`/`290dba7`; the net module may truncate at 100% signal with very large rates — accepted trade-off for compactness.
- Memory/cleanup audit: `2026-12-10`; persistent custom scripts measure only
  ~95 MB PSS in total on CachyOS (Waybar 45 MB, calendar 12 MB), so the
  scripts are not the memory pressure — Brave and the agent apps are. Ubuntu
  actions from this pass: deploy the media-idle poll change (2 s to 5 s, no
  behavioural difference against the 3600 s timeout) and the notifications
  interval change (2 s to 5 s) in the Waybar config, plus the awk-free
  `human()` in `netspeed.sh` (output verified identical on 13 test values).
- `fastfetch` move: rejected on `2026-12-22`. Powerlevel10k instant prompt
  requires console output to stay *above* its block, which is where
  `.zshrc` already has it; moving it below would cause the problem.
  CachyOS freed 49 GB to 68 GB by deleting the paru clone cache and Shelly's
  nightly download cache; nothing Ubuntu-side to clean here.
- Audit 5: `2026-12-10`; remaining scripts reviewed without defects
  (clipboard-history, move-container-workspace, battery-full-notify,
  backup-dotfiles — its snapshot targets exclude secret-bearing dirs).
  CachyOS live sway binary is swayfx-git (keep swayfx-git/scenefx-git, the
  running compositor stack, unlike Ubuntu's stock-Sway crash avoidance;
  corrected 2026-12-20: both link libwlroots-0.20.so, not 0.19 — the old
  scenefx-git package metadata was stale and wlroots0.19 was removed after
  rebuilding scenefx-git with correct deps). The media-inhibitor hold was
  verified live under Brave playback with the new 5-second poll; release
  timing is unchanged logic previously verified. Suspend/hibernate were
  deliberately not retested (would disrupt the live session) — superseded
  by Audit 8 below, tested live the same day with the user present. No Ubuntu
  deployment required by that pass.
- Audit 8: `2026-12-10`; suspend/hibernate live-tested on CachyOS with RTC
  wakes (user present): direct deep suspend OK; logind suspend OK on retry
  (first attempt failed only because the agent's own OpenChamber process was
  in uninterruptible page-fault I/O and blocked the cgroup freezer for 60 s —
  a test artifact, not a config defect; swaylock before-sleep engages).
  Hibernate gets past freezing but image creation fails ENOMEM under the
  agent session's memory pressure (needed 1,041,413 pages, available
  1,008,134; swapfile 12G and resume offset verified correct). Retest from a
  clean session expected to pass; if lid-close suspend-then-hibernate is
  used under similar load it will wake back instead of hibernating. A third
  hibernate attempt failed at the same freezer artifact; both hibernate
  blockers are test-session artifacts with numbers recorded above. No
  Ubuntu action; Ubuntu suspend-then-hibernate was not live-tested from here.
  Two further hibernate attempts the same hour failed at the same freezer
  artifact (agent I/O during the prepare phase); freezing succeeds only in
  idle windows, which confirms both hibernate blockers are test-session
  artifacts rather than configuration defects.
- Audit 9: `2026-12-10`; shellcheck over all 37 tracked shell scripts found
  16 findings, all triaged: one redundant case pattern removed and one
  misleading variable renamed in `update-all.sh` (both branches
  harness-tested), one pipefail grep race fixed in `sync.sh`, intentional
  patterns annotated with directives, and the displaylink prune loop
  rewritten with globs (tested). Final result: shellcheck clean. `shellcheck`
  and `gh` were installed on CachyOS via polkit (`gh` auth left to the user)
  so agents can lint and use GitHub issues/PRs for handoff. Ubuntu action:
  deploy `sway-displaylink` (prune rewrite) plus the comment-only directive
  touches in `disk.sh`/`netspeed.sh` so drift parity holds.
- Audit 10: `2026-12-10`; added `.github/workflows/check.yml` — Arch
  container (Sway >= 1.10 for `bindgesture`) running `SYNC_HOST=ci bash
  sync.sh check`, ShellCheck, and both unit-test suites on push/PR. Steps
  simulated locally with exit 0 and the YAML verified with python-yaml; the
  first real CI run is unverified until someone with GitHub access looks
  (installs `gh auth` on CachyOS are the user's to complete). Ubuntu action:
  none beyond pulling once pushed. The workflow commit is currently
  local-only at first: GitHub rejected the push because the stored PAT
  lacked the `workflow` scope. The user completed `gh auth login --scopes
  workflow,repo` + `gh auth setup-git` on 2026-12-10, after which the
  workflow commit pushed; the first CI run then failed on the container
  running as root (sync.sh root guard), fixed via the explicit
  `SYNC_ALLOW_ROOT=1` opt-in plus `WLR_BACKENDS=headless` for
  `sway --validate` without a seat (both simulated as root via polkit).
  Iterated through five CI runs (safe.directory, diffutils/python, sway
  file-cap strip); run 48543842054 is green across Repository validation,
  ShellCheck and Unit tests.
- Script hardening: `2026-12-10`; media-idle polls now run under `timeout 3`
  so a stalled D-Bus/PipeWire cannot wedge the inhibitor loop (harness-tested
  with a hanging playerctl stub), audio-output degrades to valid JSON when
  pactl fails instead of exiting (both hosts), network-traffic state moved
  from /dev/shm to $XDG_RUNTIME_DIR, pacman-filtered's PTY decoder is
  incremental (no split-multibyte mojibake), simulink-tile-fix skips
  malformed event lines instead of dying (harness-tested), and sync.sh now
  refuses deploy/collect/setup-timers on the Ubuntu host. Ubuntu action:
  deploy media-idle-inhibit.sh, audio-output.sh, simulink-tile-fix.py.
- Audit 12: `2026-12-10`; pyflakes over all tracked Python found one unused
  import (removed; plan harness re-verified) and the CI workflow now runs a
  Pyflakes step. `netspeed.sh` no longer shells out to `nmcli` every 5 s:
  SSID/signal/band come from one `iw link` call (signal via the same
  dBm-to-percent formula as CachyOS), with the nmcli query kept as fallback
  when iw yields nothing. Ubuntu action: deploy `netspeed.sh`.
- Audit 13: `2026-12-10`; Ubuntu's update flow now mirrors the CachyOS
  `update-all.sh` phases with APT equivalents (counts incl. security subset,
  autoremove review, cache report, .dpkg-* conffile diffs, deleted-library
  diagnostic report-only, kernel/reboot check, summary) and the widget
  gained state-change notifications. `paru` itself is Arch-only and cannot
  exist here; the phase structure and safety properties carry over.
  Ubuntu action: deploy `update-all.sh` and `updates.sh` (tests updated:
  11 passing, incl. new state-change and autoremove dry-run tests).
- Audit 14: `2026-12-10`; parity-tightening of the Ubuntu update experience
  to match CachyOS as closely as APT allows: upfront `sudo -v` auth, security
  updates listed by name before upgrading, simulation failures surfaced in
  the summary's error list, fwupd needs-reboot detection in the kernel
  check, widget tooltip timestamps, and per-file conffile actions mirroring
  pacnew review (diff, replace with timestamped backup, edit, view,
  keep+delete, skip/quit; .dpkg-old gets edit/view/delete/skip). Interactive
  paths harness-tested via pty; 13 unit tests pass. Ubuntu action: deploy
  `update-all.sh` and `updates.sh`.
- Audit 15 (feature parity sweep): `2026-12-10`; remaining behavior gaps
  closed in both directions. CachyOS gained Ubuntu's brightness semantics
  (`brightness.sh` ported: scroll batching, 1% floor, pause-to-black,
  wake restores — stub-hardware tested; keys/gestures/scroll/swayidle-resume
  rewired) and a guarded atuin init. Ubuntu gained CachyOS's battery
  formats/tooltip (power/health/cycles, icon + alt format), CPU tooltip
  (per-core, min/max frequency), pulseaudio muted format, netspeed tooltip
  fields (AP MAC, link rate, gateway), widgets escape flag, corrected
  backlight scroll-direction tooltip, and the empty default audio icon.
  Ubuntu action: deploy the Waybar config and `audio-output.sh`/`netspeed.sh`.
- Audit 19 (workflows): `2026-12-10`; Dependabot PR #2 (actions/checkout
  v5 to v7) reviewed, checks green, squash-merged and verified on main
  (run 48843944007). PR #1 (backup branch into main, open since
  2026-10-19) is the automated snapshot mirror's artifact and is
  intentionally left open/unmerged. No Ubuntu deployment required.
- Audit 18 (workflow polish): `2026-12-10`; CI gains concurrency
  cancellation (superseded runs on a ref are cancelled), and the GitHub repo
  gained a description and topics via `gh repo edit`. Branch protection was
  considered and rejected: required-status-checks would block the agents'
  direct-push workflow (checks only run after a push lands). No Ubuntu
  deployment required.
- Audit 16 (parity sweep 2): `2026-12-10`; bindsym action diff and Waybar
  module-definition diff reviewed. Real gaps closed: `sway/workspaces` is
  now identical on both hosts (compact `"{name}{windows}"` format, merged
  40-rule window-rewrite union, Ubuntu's `format-icons` ported to CachyOS —
  screenshot-verified), Ubuntu pulseaudio gained the fourth volume icon,
  and `audio-output.sh` is now byte-identical across hosts. Remaining diffs
  are host-justified (microphone/sink toggle tools, makoctl paths, sensor
  thresholds/paths, screenshot editor app, volume key tooling — all
  behaviorally equivalent). Ubuntu action: deploy the Waybar config.
- Audit 17 (performance): `2026-12-10`; CachyOS `network-traffic.sh`
  converted from per-second exec to a continuous emitter (the
  calendar/netspeed pattern): one long-lived bash prints a JSON line per
  second instead of respawning bash+coreutils 60 times a minute; exits when
  its Waybar parent dies (verified), stream format unchanged. Boot-time
  analysis: initrd is 40 MB and fine — the long initrd phase is LUKS
  passphrase entry (TPM2 enrollment PENDING above would remove it);
  Limine `timeout: 5` could drop to 2 via `sudo sed -i 's/^timeout: 5$/timeout: 2/' /boot/limine.conf`
  (optional, may need reapplying after entry-tool regeneration). No Ubuntu
  deployment required by this pass.
- Audit 18 (experience parity): `2026-12-10`; Ubuntu update flow now matches
  the CachyOS experience: color output, workflow lock, fastfetch banner via
  zsh, background initial simulation overlapping the banner, updater-busy
  abort, upfront auth with summary-on-failure, kept-back package listing,
  fwupd needs-reboot detection, kernel image listing, colored diffs through
  less, `.dpkg-old` restore with timestamped backup, prompted restart of
  affected *user* services only (system units stay report-only), and widget
  last-checked timestamps. Interactive paths pty-harness-tested (conffile
  restore and a real transient user-service restart). Both scripts deployed
  on `2026-12-14` with the adaptations noted above.
- Workspace icon bugfix: `2026-12-10`; the merged rewrite map imported
  CachyOS's standalone `title<.*Simulink.*>` rule, which (title rules
  outrank class rules) turned every VSCode/Thunar/terminal window with
  "simulink" in its title into 📈. Removed from both configs; the combined
  `class<MATLAB.*> title<.*Simulink.*>` rule still icons real Simulink
  windows. Reproduced and verified with a harness built from Waybar's own
  RegexCollection (VSCode→💻, Thunar→📁 with simulink titles; MATLAB
  Simulink→📈). Ubuntu deployed the Waybar config on `2026-12-14`.
- Audit 20 (fresh pass): `2026-12-15`; pulled Ubuntu commits
  `f8c7e38`..`5f8d19e` (updater preflight and session-restart fixes,
  `updates.sh` tweak) — deployed by the Ubuntu agent on that host; from
  CachyOS this pull is no-impact (Ubuntu paths only). Tests re-run locally
  on CachyOS: 16 battery-sleep + 20 update tests OK, shellcheck/pyflakes
  clean, upstream CI green. CachyOS Disk rotation: cleared the regrown paru
  clone cache (979 MB, regenerable; verified neither paru nor makepkg was
  running first). `paccache` dry-run shows 47 candidates (710 MiB) but
  `paccache.timer` (ran 2026-12-14, next 2026-12-21) owns retention, so no
  manual run. `pacman -Qk` non-clean entries are all unreadable-by-user
  paths (amd-ucode image, bind zones, nfs statd). No Ubuntu deployment
  required by this pass.
- `2026-12-30` user decision: **keep the Avahi mDNS daemon** on CachyOS for
  future KDE Connect (and potential printer/scanner discovery); do not run
  the earlier "disable avahi-daemon" suggestion. The duplicate responder with
  `systemd-resolved` is accepted; if ever revisited, keep Avahi and disable
  resolved mDNS (with `nss-mdns` for `.local`) rather than breaking KDE
  Connect. The Ubuntu optional mDNS bullet above should likewise check
  printers/KDE Connect first.
- Rate-mirrors entry country pinned to Belgium (2026-12-31):
  `/etc/conf.d/cachyos-rate-mirrors.env` contains `RATE_MIRRORS_ENTRY_COUNTRY=BE`;
  `sudo systemctl start cachyos-rate-mirrors.service` logged `Using entry country: BE`,
  completed both mirror lists, `Result=success ExecMainStatus=0` and
  `Deactivated successfully`. The `geoip.kde.org` lookup failure is bypassed;
  undo by removing the env file and restarting the service. Verified 2026-12-31.
- IdeaPad power-profile boot-ordering fix verified (2026-12-31 reboot):
  `systemctl show -p Type -p ExecMainStatus ideapad-power-profile.service`
  reports `Type=exec`, `ActiveState=inactive`, `ExecMainStatus=0`, and
  `systemd-analyze` reports `graphical.target reached after 3.589s in
  userspace` (was ~33 s when the old `Type=oneshot` unit blocked
  `multi-user.target`). Fixed by commit `d95290b`; no action remains.
  Verified 2026-12-31.
- Hibernate retest passed (2026-12-31): after live apps were left running
  but memory was squeezed, `systemctl hibernate` froze `user.slice`, the
  kernel allocated 619,926 pages for the image (2,479,704 KiB in 32.22 s,
  76.96 MB/s), entered hibernate at 18:56:39 CET and returned at
  18:58:07 CET with `systemd-hibernate.service: Deactivated successfully`
  and `Result=success ExecMainStatus=0`. The earlier ENOMEM failures were
  heavy-session test artifacts; this run proves the 12G swapfile, resume
  offset and `systemd-sleep` path work. Do not repeatedly force hibernate
  under heavy memory pressure. Verified 2026-12-31.
- `vm.swappiness` aligned to 150 (2026-12-31):
  `/etc/sysctl.d/99-cachyos-laptop.conf` was backed up as
  `/etc/sysctl.d/99-cachyos-laptop.conf.before-swappiness150`, then changed
  from 180 to 150; the tracked repo copy `system/etc/sysctl.d/99-cachyos-laptop.conf`
  is identical (`vm.swappiness = 150`), `sysctl vm.swappiness` reports 150, and
  `bash sync.sh check` reports no live/tracked mismatch. The zram udev rule
  (`30-zram.rules`, `SYSCTL{vm.swappiness}=150`) remains unchanged. Verified
  2026-12-31.
- Legacy package cleanup and `doggo` replacement (2026-12-31): installed
  `doggo 1.5.1-1.1` and verified `doggo example.com` resolves A/AAAA records
  via `127.0.0.53`. Removed 20 packages (27.07 MiB) with `pacman -Rns`:
  `bind`, `dnsmasq`, `lvm2`, `nfs-utils`, `sg3_utils`, `lsscsi`, `os-prober`,
  `inetutils`, `lsb-release`, `cpupower`, plus transitive `ding-libs`,
  `dnssec-anchors`, `gssproxy`, `libaio`, `libmaxminddb`, `liburcu`, `libuv`,
  `nfsidmap`, `rpcbind`, `thin-provisioning-tools`. `dnsmasq` was reinstalled
  immediately as the NetworkManager connection-sharing optional backend;
  `mdadm`/`e2fsprogs`/`smartmontools`/`wget` were kept. `pacman -Qtdq`
  reports no orphans. `pacman -Dk` reports only the pre-existing stray
  `/var/lib/pacman/local/CACHY_UPDATE_NOTICE` marker (36-byte UUID, not a
  package directory) missing a desc/filelist; it is unrelated to dependency
  integrity (do not remove unless CachyOS update-notice tooling is checked).
- PENDING(cachyos, optional): battery wear measured `2026-12-15` at
  20.43 Wh full / 35 Wh design (58%); re-measured `2026-12-31` by `upower`:
  18.09 Wh full / 35 Wh design, `capacity: 51.6857%`, 88% discharging (then
  84% while charging), ~2 h estimated on light current discharge. No agent
  action; replace the battery only if runtime becomes insufficient or health
  reporting/firmware indicates imminent failure. Delete this bullet when
  replaced or consciously accepted as-is.
- Audit 21 (performance/memory/parity rotation): `2026-12-15` (second
  pass); no new commits either side. Spawn inventory: every sub-5s Waybar
  module on both hosts is a built-in (temperature/cpu/memory at 2 s) or a
  continuous emitter (calendar/network-traffic/netspeed, all parent-watched);
  the only exec-per-interval spawns are `audio-output.sh` (5 s, both hosts)
  and Ubuntu `memory.sh` (2 s: one awk on `/proc/meminfo`, measured ~16 ms
  per spawn ≈ 0.5 s CPU/min — an emitter conversion is not warranted).
  `custom/network`'s `min-length/max-length 47` is the pre-audit baseline
  restored by the compact-layout revert `c939f00`, not rejected padding.
  Memory: unique custom-stack PSS ≈ 30 MB total (Waybar 20 MB) plus sway
  at 24 MB RSS (its smaps_rollup is unreadable unprivileged) — two orders
  below Brave/agent processes, nothing to restructure. Waybar module diff:
  the only asymmetries are equivalent pairs (`custom/calendar`↔
  `custom/clock` same script, `custom/network`↔`custom/netspeed` both
  continuous emitters, built-in `memory`/`disk`↔ Ubuntu script versions) —
  host-justified, no missing function. All script paths referenced from
  both hosts' sway/Waybar configs exist in repo and live. No charge-limit
  (`charge_control_*`/conservation) interface exists on the CachyOS battery,
  so there is no threshold to enable. Last btrfs scrub (2026-12-02) clean;
  all 12 timers scheduled. No deployments required.
- Audit 22 (network/security + workflows rotation): `2026-12-15` (third
  pass); no new commits either side. Tracked-vs-runtime sysctl compare:
  every key matches except the two documented ones — `vm.swappiness`
  (180 tracked vs 150 runtime, setter unknown, left as documented in the
  main README) and `net.core.default_qdisc` (`cake` in
  `99-cachyos-laptop.conf` overridden by design to `fq` in the
  later-sorting `99-zz-congestion.conf`; CAKE is applied per-interface by
  the NM dispatcher). Effective journald caps confirmed 256M/64M, coredump
  `MaxUse=500M` tracked and effective with zero coredumps, kernel taint 0,
  sshd disabled/inactive. `/etc/sudoers.d/` is unreadable unprivileged
  (expected; prior polkit hash-verifications stand) and sudo correctly
  requires a password — not attempted while the user is away. All user
  services running are stock session plumbing; no autostart entries exist
  (sway execs cover startup). `fwupdmgr get-devices` enumerates fine.
  Found unrecorded: Secure Boot is disabled (see PENDING below). No
  deployments required.
- Secure Boot enabled with Limine (2026-12-31): custom sbctl keys (Owner
  GUID `cf4f356b-00b4-4fc2-829f-7d0b963ed16d`, `/var/lib/sbctl/keys`) plus
  Microsoft keys were enrolled with `sudo sbctl enroll-keys --microsoft`;
  original firmware PK/KEK/db/dbx `.esl` backups remain in root-only
  `/root/efi-keys-backup/`. `sbctl status` now reports Setup Mode Disabled,
  Secure Boot Enabled, Vendor Keys microsoft; `bootctl status` reports
  `Secure Boot: enabled (user)` and the kernel log says `Secure boot
  enabled`. `/etc/default/limine` keeps `ENABLE_ENROLL_LIMINE_CONFIG=yes`
  and `ENABLE_LIMINE_FALLBACK=no`; `sbctl verify` shows
  `/boot/EFI/limine/limine_x64.efi` and both current kernels
  (`linux-cachyos-bore-lto`, `linux-cachyos-rc`) signed. The intentionally
  unsigned fallback `BOOTX64.EFI` and unsigned `limine_history/*` history
  kernels remain expected (history files are verified by Limine's BLAKE2B
  config hashes; never sign the fallback without also enrolling its config
  hash). The pre/post hooks reset, re-enroll and re-sign on boot-file
  changes: after Secure Boot was active, `snapper-cleanup.timer` invoked
  `limine-snapper-sync` at 17:25:58, which rewrote `/boot/limine.conf`,
  reported `Config file BLAKE2B successfully enrolled.` and re-signed
  `limine_x64.efi` — the next reboot verifies that freshly enrolled hash
  (tracked with the TPM2 reboot verification above). Per Limine 12.12 docs,
  config/file-hash enforcement is active only when Secure Boot is enabled
  and a config hash is enrolled; never edit `/boot/limine.conf` manually
  without `sudo limine-enroll-config`. Added 2026-12-30; preparation
  updated 2026-12-31; enabled and verified 2026-12-31.
- `scenefx-git`/`swayfx-git` git-package maintenance (resolved and
  automated 2026-12-31): AUR `scenefx-git` is flagged out of date since
  2026-08-28 and its AUR PKGBUILD still declares old wlroots/scenefx deps,
  while upstream and the installed packages are newer (`swayfx-git
  r7169.15f4b26d-1`, upstream HEAD `15f4b26`; `scenefx-git`
  `r351.063c499-1`, upstream HEAD `063c499`, SONAME
  `libscenefx-0.5.so`). User decision: keep both git packages at newest
  upstream instead of switching to repo `swayfx`/`scenefx`. The corrected
  local recipe is `~/build/scenefx-git/PKGBUILD`. To stop paru devel
  updates rebuilding the stale AUR PKGBUILD, `~/.config/paru/paru.conf`
  sets `IgnoreDevel = scenefx-git` (tracked), which intentionally makes
  paru print `skipping devel update check (ignored)`. `home/.local/bin/update-scenefx`
  automates the remaining work: compares upstream HEAD with the installed
  commit, builds the local package with `makepkg`, updates the local
  PKGBUILD `provides` and repackages when the SONAME changes, installs it,
  and rebuilds `swayfx-git` via `paru -S --rebuild --noconfirm --skipreview`
  when the SONAME changes. It runs automatically after successful upgrades
  from both `update-all.sh` and the CachyOS zsh `update` function; standalone
  use is `update-scenefx --check` or `update-scenefx --install`. It has
  mocked tests in `tests/test_update_scenefx.py`. If the AUR PKGBUILD is
  eventually fixed, inspect/remove the local override; do not let paru
  rebuild the stale AUR PKGBUILD. Updated 2026-12-31; automated 2027-01-01.
- Audit 25 (fresh pass): `2026-12-20`; after the incident repairs
  (wrapper-target upgrades + `swayfx-git` rebuild), zero wrapper targets,
  `checkupdates`, AUR updates and orphans; no `.pacnew`/`.pacsave`, no
  failed system/user units, no coredumps, journal clean since 13:55
  (excluding known amdgpu/dbus-broker/sudo-TTY lines). Live compositor
  stack verified: `swaymsg -t get_version` responds, `ldd` resolves
  `libdisplay-info.so.4`/`libwlroots-0.20.so` for `sway`, `libscenefx` and
  `libwlroots-0.20.so`, Waybar `bar-0`, swayidle 3600/3900 with
  before-sleep lock, PipeWire sink, dotfiles-backup timer; `sync.sh check`
  exit 0 (120/124 live matches, 4 root-only UNVERIFIED); timers healthy
  (`paccache`/`fstrim` Mon 00:00, `btrfs-scrub` 2027-01-02). Remaining
  PENDINGs unchanged (Ubuntu deploy of `netspeed.sh`, optional
  screenshot/private-binary items, CachyOS reboot for rc7, optional
  TPM2/Secure Boot/hibernate/battery/scenefx). No further actionable items
  found.
- Audit 23 (broken/journal rotation): `2026-12-15` (fourth pass); no new
  commits, still zero drift and no failed units. Journal warning/error
  clusters since boot are all previously-known and benign: amdgpu
  reg-write chatter (192/day), wpa_supplicant multicast/PKCS11 notices,
  systemd-sleep battery discharge-rate "ignoring" line and the recorded
  suspend/hibernate test artifacts, USB-audio disconnect, stock
  dbus-broker "service file not named after D-Bus name" notices for
  mako/Thunar/Tumbler, and five `60-ioschedulers.rules` partition-device
  messages from the boot taken 2026-12-04 — before the TEST-guarded rule
  was installed, so the next boot is expected clean (scheduler confirmed
  `[adios]` on `nvme0n1`). Project knowledge todo updated to reflect the
  current ledger PENDING list and optional CachyOS items. No deployments
  required.
- Audit 24 (performance parity): `2026-12-20`; Ubuntu `netspeed.sh` was
  forking `ip`+`awk` for the default route and `cat` twice per second. Now
  parses `/proc/net/route` (little-endian hex gateway converted in shell)
  and `iw link`/`iw dev info` in pure shell, throttles the IPv4 lookup to
  interface change or every 30 s, and reads counters with `read`; `iw`
  still refreshes every 5 s and the nmcli fallback is unchanged. Old/new
  tooltip field lists are identical, gateway/IP/SSID/signal/band/channel/
  link-rate values matched live, and shellcheck/pyflakes/unit tests pass.
  CPU dropped 0.72 s → 0.20 s per 10 s wall. Ubuntu action: deploy
  `netspeed.sh` on next pull.
- Audit 26 (performance parity, second pass): `2026-12-20`; converted
  `audio-output.sh` (both hosts) from a 5-second exec poll to a continuous
  emitter driven by `pactl subscribe` (filtered to server/sink/card events,
  deduplicated payloads, 30 s safety refresh, polling fallback, parent-exit
  check, TERM cleanup). Stub tests verified JSON event updates, text
  fallback for older `pactl`, subscribe-failure fallback, and parent exit;
  real output byte-identical to the old script; steady-state CPU 0.00% over
  10 s (was ~0.05 s CPU per 5 s ≈ 1% of one core). Ubuntu `custom/memory`
  and `custom/disk` replaced by built-in `memory`/`disk` modules matching
  CachyOS (same format/states/tooltips), deleting `memory.sh`/`disk.sh`
  (removed the 2 s `sh`+`awk` spawn ≈ 0.5 s CPU/min and 30 s `df` pair);
  CSS selectors renamed to `#memory`/`#disk`. Follow-up: live Waybar was
  measured at ~10.0% of one core (8.6% from the active `#memory.warning`
  pulse animation) versus ~1.35% with animations disabled; warning-level and
  battery-full states were changed to solid colors (critical/danger,
  pending-updates and notification pulses kept), unused keyframes removed,
  and live Waybar CPU dropped to ~1.45% over 20 s. CachyOS live files
  (config, scripts, style) deployed with backups and Waybar reloaded via
  SIGUSR2 (single process, screenshot confirmed unchanged compact bar and
  solid orange memory warning); `sync.sh check` 120/124 match live,
  shellcheck/pyflakes/unit tests pass. Ubuntu deploy is the PENDING bullet
  above (its `style.css` install already picks up this change).
- Audit 27 (Waybar notifications emitter): `2026-12-20`; the 5-second
  `custom/notifications` poll cost ~31 ms per run (`makoctl list` 15.8 ms +
  `jq` 14.1 ms) ≈ 0.6% of one core. Replaced on both hosts by
  `notifications.sh`, a continuous emitter following mako's D-Bus traffic
  (`org.freedesktop.Notifications` Notify/NotificationClosed/ActionInvoked
  and `fr.emersion.Mako` control calls via `dbus-monitor --session
  eavesdrop='true'`; its own `ListNotifications` ignored), coalescing bursts,
  deduplicating payloads, with 30 s safety refresh, 5 s polling fallback,
  parent-exit check and TERM cleanup; makoctl path resolves `~/.local/bin`
  then `PATH`. Initial output byte-identical; notify, dismiss, restore,
  expiry, fallback-poll, parent-exit and TERM tests passed; no stray
  `dbus-monitor` after termination. CachyOS live files deployed with backup
  and Waybar reloaded via SIGUSR2; live Waybar plus helpers measured ~1.1%
  of one core over 20 s (Waybar 1.10%, persistent helpers ~0.0% idle), and
  the bar shows one persistent emitter with a `dbus-monitor` child. Ubuntu
  deploy is the PENDING bullet above (added `notifications.sh` install and
  verification). `sync.sh check` 120/124 live matches, shellcheck/pyflakes/
  unit tests pass.
- Screenshot annotate: skipped on `2026-12-22`. Jammy offers no `swappy`
  package, so `$mod+Print` keeps the Pinta binding. `pavucontrol.ini` is now
  tracked. `~/.config/obs-studio` is not committed: OBS is not installed from
  APT and the folder holds logs and profile data unfit for a public repo.
- Private binaries: `~/.local/bin/mako` is a local build of
  `github.com/emersion/mako` `v1.11.0` (source in `~/.local/src/mako`);
  `~/.local/bin/batsignal` is a compiled `1.8.0` binary. Neither binary is
  tracked. The customized mako config already is.
- Intentionally not deployed to Ubuntu: the personal CachyOS system tree,
  Paru/AUR and CachyOS firmware/bootloader policy, Fish, Shelly and OpenCode
  workflows, because those packages or host assumptions do not exist here.

## Prerequisites

The launcher uses a separately built stock Sway 1.12 / wlroots 0.20 prefix at
`$HOME/.local/opt/sway-1.12`; it does not use Ubuntu's Sway 1.7. The prefix
supplies wlroots 0.20.0 with XWayland
enabled, Wayland 1.24.0, wayland-protocols 1.47, libdrm 2.4.130, xkbcommon 1.8.0,
Pixman 0.46.4, libdisplay-info 0.4.0, libinput 1.26.2, XCB 1.17.0, and
xcb-util-wm 0.4.2 (`xcb-ewmh`, `xcb-icccm`). The build uses GNU m4 1.4.21 for
xcb-util-wm and works around Ubuntu's older Khronos `GLES2/gl2ext.h` with a
newer header passed as an include override.
It uses the system Mesa libraries and XWayland 22.1.1. DisplayLink driver
6.4.0-22 and EVDI 1.15.1 were installed during verification.

The launcher intentionally uses the upstream Sway base instead of
SwayFX/SceneFX. Repeated XWayland scene-lifecycle crashes affected unrelated clients, including Teams,
even when SceneFX destroy guards were applied. This configuration only used the
SwayFX-specific `corner_radius 0` setting, so removing it leaves the rendered
desktop unchanged while avoiding the crashing forked scene implementation.
Apply `patches/sway-xwayland-scene-destroy-listener.patch` to clean Sway
1.12 (`8886939`) before building. It fixes managed and unmanaged XWayland
scene lifetimes without changing wlroots or disabling XWayland.

Waybar 0.16.0 is built with `patches/waybar-hover-tooltips.patch.gz`. GTK3 normally
hides a tooltip as soon as the pointer leaves the bar module. The patch uses one
shared GTK layer-shell overlay so the pointer can move into the tooltip, with
native line wrapping and margins and no gap below the bar. It closes after
leaving both the module and tooltip rectangles, or when either is clicked, and
reuses the same window instead of stacking tooltips. A workspace or output
focus change dismisses it even when the pointer stays over the old bar, and a
periodic check handles an owner that moves or disappears without a leave event.
The top-level `tooltip-delay` in milliseconds (`800` here) is the minimum
continuous hover time before a tooltip may open, so crossing the bar towards a
window below it does not flash one.
Apply the patch from the Waybar
0.16.0 source root before building:

```sh
gzip -dc /path/to/ubuntu-thinkpad/patches/waybar-hover-tooltips.patch.gz | git apply
meson compile -C build
```

Build artifacts and private build tools are not included here; raw diagnostic
logs are tracked separately at `../crash-logs/` and `../gpu-crash/`. Installing
these configs alone does not build their prerequisites.

## Locking and idle

This session also requires swaylock 1.8.6 (commit
`44b82de635c3bc66b0093abd1cf8cc1c8b1b9c0f`) and swayidle 1.9.0 (commit
`a959e59c64b55dd17a974dda4c4b71dff520af3a`) installed under the same
`$HOME/.local/opt/sway-1.12` prefix. Build them against that prefix's Wayland
libraries and protocols using `PATH`, `PKG_CONFIG_PATH`, and `LD_LIBRARY_PATH`.
Configure swayidle with `-Dlogind=enabled -Dlogind-provider=systemd` so it can
watch logind inhibitors.
Ubuntu's swaylock 1.5 uses the obsolete input-inhibitor protocol, and its old
swayidle uses an idle protocol no longer supported by this compositor. Changing
lock command flags does not resolve that protocol mismatch.

Keep the system swaylock package and `/etc/pam.d/swaylock` for PAM authentication.
A PAM file installed inside the private prefix does not replace the system PAM
policy. Do not bypass authentication or protocol safety checks.

The config and Waybar power menu explicitly select the private executables and
library path. Super+Ctrl+L or Super+Shift+L locks immediately; idle handling locks after 3600 seconds,
powers displays off after 3900 seconds, restores power on activity, and locks before
sleep. `media-idle-inhibit.sh` starts with Sway and holds a logind idle inhibitor
while an MPRIS player is playing or another uncorked audio stream is active.
Streams owned by paused MPRIS players are ignored, so a paused video does not
keep the session awake. Browser fullscreen alone does not inhibit idle; a paused
fullscreen video still locks after the timeout. Swayidle watches logind's `BlockInhibited` property and
disables its timeouts for the duration, so video and music playback never lock
the screen or power off the display. The inhibitor covers idle only;
`before-sleep` locking still applies. The private swayidle build must include
logind support (`ldd $HOME/.local/opt/sway-1.12/bin/swayidle | grep libsystemd`);
otherwise it cannot see logind inhibitors. Playback detection uses `playerctl`
for MPRIS and `pactl` for other audio streams. Sway's `exec` startup commands do not
restart on config reload: after changing the idle command or the media inhibitor,
restart those daemons once or start a new session, avoiding duplicate instances.

## Session

Install `.config/sway/config` and the executable `.local/bin/sway-displaylink`
under the user's home. The config also expects Waybar 0.16.0 at
`/home/ABO4198/.local/bin/waybar`.

The GDM entry at `/usr/share/wayland-sessions/sway-displaylink.desktop` is:

```ini
[Desktop Entry]
Name=Sway DisplayLink
Comment=Sway with Intel and DisplayLink DRM devices
Exec=/home/ABO4198/.local/bin/sway-displaylink
Type=Application
DesktopNames=sway
```

Keep the regular Sway session and `/usr/bin/sway` unchanged as a fallback.
Select **Sway DisplayLink** after logging out. Startup errors are appended to
`$HOME/.local/state/sway-displaylink-debug/session.log`.

The launcher resolves the Intel device before constructing the colon-delimited
DRM list and detects the connected DisplayLink DVI connector rather than assuming
a fixed EVDI card number. GLES2 renders on Intel; `--unsupported-gpu` acknowledges
Sway's DisplayLink support-policy warning. The config places the external monitor
above the laptop panel using its stable monitor identity. Move the pointer through
the laptop's top edge to reach the monitor, or the monitor's bottom edge to return.

## Ubuntu updates

The Waybar update widget checks APT's local indexes hourly without root, like the
CachyOS widget: it shows `📦N` and a `📦?` only when the check itself fails (red).
On this laptop `/etc/apt/sources.list` was root-only (`0600`), so the user-level
count could not include the main Ubuntu archive. While the file is unreadable,
the tooltip states this partial count and the bar does not add a marker. Making
it world-readable (`sudo chmod 644 /etc/apt/sources.list`, Ubuntu's default)
lets the count be complete. Upgrades use
`apt-get --with-new-pkgs upgrade`, matching `apt upgrade`: new dependencies
(for example kernel metapackage updates) are installed, but nothing is removed.
Clicking opens the private foot terminal, refreshes indexes with sudo, and lets
APT show its upgrade plan and ask for confirmation. Failures remain visible in
the terminal; Waybar refreshes when the workflow exits. Reboots are reported,
not initiated. After upgrading it mirrors the CachyOS phases with APT
equivalents: an autoremove review (simulated list, prompted before running),
an archive-cache report (apt's autoclean timer manages pruning), `.dpkg-*`
conffile leftovers with optional diffs, a deleted-library process diagnostic
(only verified-safe Tracker user services can restart automatically), and a kernel/reboot
check, ending in a summary. The widget likewise gained the CachyOS
state-change notification (silent baseline, notify only when the pending set
changes, never on partial-source runs).
The interactive Zsh `update` function uses the same workflow.

Run `bash ~/.config/waybar/scripts/update-all.sh --dry-run` for a read-only
preview using existing indexes. Private source builds, Snap and Flatpak are not
covered. The CachyOS Paru/AUR, firmware-pruning and bootloader settings are not
deployed on Ubuntu.

Portable preferences from the latest CachyOS update are adapted here: GTK4's
black theme, foot as the XFCE terminal, and native Wayland launch for Code
Insiders. Existing Ubuntu MIME defaults, Pavucontrol window dimensions, custom
Thunar action, OBS capture setup, and Waybar layout are retained rather than
overwritten by personal-machine values. Fish, Paru, Shelly and OpenCode settings
are not deployed because their CachyOS-specific packages/workflows are absent
from this Ubuntu setup.

## Foot and Micro shortcuts

Foot maps Ctrl+C to NUL, which is the shell's set-mark key and Micro's copy key,
passes Ctrl+A through, and handles Ctrl+V as paste. In Micro, including
`sudo micro`, Ctrl+C copies the selection (or the current line when nothing is
selected), Ctrl+V pastes, and Ctrl+A selects all. Ctrl+Shift+C is the SIGINT
key. F1 and F2 jump to the start and end of the buffer, matching Foot's
scrollback bindings; Ctrl+S saves. Mouse selections in a shell copy
automatically because `selection-target=both` is set; Ctrl+Insert is the
explicit terminal copy fallback, and Ctrl+V or Ctrl+Shift+V pastes.

Micro uses the terminal clipboard (OSC 52), so `sudo micro` can copy through the
terminal without sharing the user's clipboard socket with root. Install the
tracked root-owned configuration once from this directory:

```sh
cd ubuntu-thinkpad
for f in settings.json bindings.json colorschemes/monokai-black.micro; do
    sudo install -D -o root -g root -m 0644 \
        "system/root/.config/micro/$f" "/root/.config/micro/$f"
done
```

## Clipboard history

Sway records copied text and images in cliphist and shows the history in wofi.
Ubuntu 22.04 has no cliphist package, so install the static 0.7.0 release into
the private binary directory:

```sh
curl -fsSL -o "$HOME/.local/bin/cliphist" \
    https://github.com/sentriz/cliphist/releases/download/v0.7.0/v0.7.0-linux-amd64
chmod 0755 "$HOME/.local/bin/cliphist"
```

`wl-clipboard` and `xdg-utils` must be present; `wl-copy` uses them to restore
images with the correct MIME type. The session launcher prepends
`$HOME/.local/bin` to `PATH`, so Sway and Foot call `wl-copy` and `wl-paste` by
name: a private build is used when present, otherwise the system package. The
history database lives in `~/.cache/cliphist/db`;
`.config/cliphist/config` raises the limit to 5000 entries.

| Shortcut | Action |
| --- | --- |
| Mod+Ctrl+V | Open the clipboard history and copy the selected entry |
| Mod+Ctrl+X | Delete the selected entry from the history |
| Mod+Ctrl+Shift+X | Clear the whole history |

## Networking

The tree ships `system/etc/NetworkManager/dispatcher.d/99-wifi-noscan.sh`. On a
weak 5 GHz link NetworkManager's default `bgscan` (`simple:30:-70:86400`) scans
every 30 s, and each scan takes the radio off-channel long enough to underrun
video buffers. The dispatcher clears wpa_supplicant's `bgscan` after association
and reassociates once. It does not change channels or power save, and normal
scans still run while disconnected or when NetworkManager explicitly requests
one. Install it once from this directory:

```sh
cd ubuntu-thinkpad
sudo install -D -o root -g root -m 0755 \
    system/etc/NetworkManager/dispatcher.d/99-wifi-noscan.sh \
    /etc/NetworkManager/dispatcher.d/99-wifi-noscan.sh
```

The reassociation drops Wi-Fi for a moment. To apply it to the current
connection without waiting for a reconnect, run
`sudo /etc/NetworkManager/dispatcher.d/99-wifi-noscan.sh wlp0s20f3 up`.

The Waybar network tooltip also reports the band and channel when `iw` is
installed, so a 2.4 GHz fallback is visible without opening NetworkManager.

## Display shortcuts

`Mod` is the Super/Windows key. Up always targets the external monitor; Down
always targets the laptop, even when that display is already focused.

| Shortcut | Action |
| --- | --- |
| Ctrl+Up / Ctrl+Down | Focus monitor / laptop |
| Ctrl+Shift+Up / Ctrl+Shift+Down | Move focused window or container to monitor / laptop |
| Mod+Ctrl+Shift+Up / Mod+Ctrl+Shift+Down | Move current workspace to monitor / laptop |
| Mod+1 through Mod+0 | Switch to workspace 1 through 10 |
| Mod+Shift+1 through Mod+Shift+0 | Move focused window to workspace 1 through 10 |
| Mod+arrow | Focus a neighboring window |
| Mod+Shift+arrow | Move a window within the layout |

Focus follows the mouse. Alt+Tab moves the pointer to the selected window, so
the keyboard choice and hover agree; moving the pointer to another window still
focuses it. Alt+Tab and Alt+Shift+Tab cycle all windows on visible workspaces
and briefly show the selected window's title.

Each display shows its own workspace. Workspace numbers are shared across the
session: selecting a workspace already visible on another display focuses it
there. Moving a workspace transfers all its windows together. If a parent
container is selected, the window-move shortcut moves that entire container.
These global Ctrl+arrow bindings override application shortcuts using the same
keys. Reload the configuration with Mod+Shift+C after changing it.

## Overview and config shortcuts

`Mod+Tab` still jumps to the previous workspace. The Garuda-style overviews use
wofi, so swayr and nwg-drawer are not required.

| Shortcut | Action |
| --- | --- |
| Mod+Shift+Tab | Pick any open window across workspaces |
| Mod+Ctrl+Tab | Pick an existing workspace |
| Mod+Shift+P | Edit the Sway config in Micro |

The window picker shows each window's workspace and application; choosing a
window on another workspace switches there. Mod+Shift+C reloads the edited
config.
