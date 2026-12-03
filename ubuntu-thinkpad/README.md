# Ubuntu ThinkPad Sway DisplayLink

Working setup: Intel laptop panel plus Eizo EV2316W through a ThinkPad Hybrid
USB-C/USB-A DisplayLink dock (DUD9011D1), on Ubuntu 22.04.

## Prerequisites

The launcher requires a separately built swayfx stack at
`$HOME/.local/opt/swayfx` (swayfx 0.6.1 with scenefx 0.5) on top of the private
Sway 1.12 / wlroots 0.20 prefix at `$HOME/.local/opt/sway-1.12`; it does not use
Ubuntu's Sway 1.7. The sway-1.12 prefix supplies wlroots 0.20.0 with XWayland
enabled, Wayland 1.24.0, wayland-protocols 1.47, libdrm 2.4.130, xkbcommon 1.8.0,
Pixman 0.46.4, libdisplay-info 0.4.0, libinput 1.26.2, XCB 1.17.0, and
xcb-util-wm 0.4.2 (`xcb-ewmh`, `xcb-icccm`). The swayfx build uses GNU m4 1.4.21
for xcb-util-wm. The build works around Ubuntu's older Khronos `GLES2/gl2ext.h`
with a newer header passed as an include override.
It uses the system Mesa libraries and XWayland 22.1.1. DisplayLink driver
6.4.0-22 and EVDI 1.15.1 were installed during verification.

SwayFX 0.6.1 is built with
`patches/swayfx-xwayland-surface-destroy.patch.gz`. The patch safely unlinks and
reinitializes the XWayland scene destroy listeners exactly once, invalidates
surface and image-capture scene pointers when wlroots destroys them, and defers
owned scene teardown until the active Wayland unmap dispatch has finished.
Without it, GlobalProtect UI teardown can abort or use freed scene nodes and
force the desktop session to close. Apply it from the SwayFX 0.6.1 source root
before building:

```sh
gzip -dc /path/to/ubuntu-thinkpad/patches/swayfx-xwayland-surface-destroy.patch.gz | git apply
meson compile -C build
```

Waybar 0.16.0 is built with `patches/waybar-hover-tooltips.patch.gz`. GTK3 normally
hides a tooltip as soon as the pointer leaves the bar module. The patch uses one
shared GTK layer-shell overlay so the pointer can move into the tooltip, with
native line wrapping and margins and no gap below the bar. It closes only after
leaving both the module and tooltip rectangles and reuses the same window instead
of stacking tooltips. A workspace or output focus change dismisses it even when
the pointer stays over the old bar, and a periodic check handles an owner that
moves or disappears without a leave event. Apply the patch from the Waybar
0.16.0 source root before building:

```sh
gzip -dc /path/to/ubuntu-thinkpad/patches/waybar-hover-tooltips.patch.gz | git apply
meson compile -C build
```

Build artifacts, private build tools, crash dumps, and diagnostic logs are not
included here. Installing these configs alone does not build their prerequisites.

## Locking and idle

This session also requires swaylock 1.8.6 (commit
`44b82de635c3bc66b0093abd1cf8cc1c8b1b9c0f`) and swayidle 1.9.0 (commit
`a959e59c64b55dd17a974dda4c4b71dff520af3a`) installed under the same
`$HOME/.local/opt/sway-1.12` prefix. Build them against that prefix's Wayland
libraries and protocols using `PATH`, `PKG_CONFIG_PATH`, and `LD_LIBRARY_PATH`.
Ubuntu's swaylock 1.5 uses the obsolete input-inhibitor protocol, and its old
swayidle uses an idle protocol no longer supported by this compositor. Changing
lock command flags does not resolve that protocol mismatch.

Keep the system swaylock package and `/etc/pam.d/swaylock` for PAM authentication.
A PAM file installed inside the private prefix does not replace the system PAM
policy. Do not bypass authentication or protocol safety checks.

The config and Waybar power menu explicitly select the private executables and
library path. Super+Ctrl+L or Super+Shift+L locks immediately; idle handling locks after 600 seconds,
powers displays off after 900 seconds, restores power on activity, and locks before
sleep. Sway's `exec` startup commands do not restart on config reload: after changing
the idle command, restart that daemon once or start a new session, avoiding duplicate
instances. The updated daemon was already started manually in the current session.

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
not initiated. No extra service restarts, package removal or cache cleanup are
requested (package maintainer scripts may still restart services normally).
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
