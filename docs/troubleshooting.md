[< Back to README](../README.md)

# Troubleshooting

Run the built-in doctor first — it detects most of the problems on this page and prints fix commands inline:

```bash
# Deb / RPM install
claude-desktop-unofficial --doctor

# AppImage
./claude-desktop-unofficial-*.AppImage --doctor
```

## Built-in Diagnostics

`--doctor` runs this check set (from `scripts/doctor.sh`) and prints pass/fail results with suggested fixes:

| Check | What it verifies |
|-------|-----------------|
| Installed version | Package version from the manager that owns the install (rpm ownership of the binary is probed first, then dpkg) |
| Version drift | Installed upstream version vs the newest in Anthropic's official APT pool (network best-effort; skipped offline) |
| Package-name collision | Warns when a legacy pre-rename `claude-desktop` install from this project sits alongside Anthropic's official APT repo — before the rename to `claude-desktop-unofficial` both pools shipped a package named `claude-desktop`, and whichever version sorts higher wins on upgrade |
| Display server | Wayland/X11 detection and the XWayland/native-Wayland mode in effect |
| Input method | IBus/GTK immodule sanity (ibus-gtk3 installed, immodules cache fresh, XWayland-routes-IBus-through-XIM note) |
| Legacy environment | Warns on 2.x variables no longer honored (`CLAUDE_TITLEBAR_STYLE`, `CLAUDE_MENU_BAR`, `CLAUDE_KEEP_AWAKE`); `CLAUDE_QUIT_ON_CLOSE` gets a pointer to its native replacement, Settings > General > System Tray |
| Org plugins (old directory) | Warns when `/etc/claude/org-plugins` still holds plugins that `/etc/claude-desktop/org-plugins` lacks; the app stopped reading the old directory in v3.3.22 |
| Electron binary | The official ELF at `/usr/lib/claude-desktop-unofficial/claude-desktop` exists and is executable |
| Chrome sandbox | `/usr/lib/claude-desktop-unofficial/chrome-sandbox` has 4755/root |
| User namespaces | AppArmor userns restriction and whether the `claude-desktop-unofficial` profile is loaded (Ubuntu 24.04+; run with `sudo` to confirm the kernel-loaded state) |
| SingletonLock | Stale lock file detection |
| Password store | Reports upstream `os_crypt` autodetect vs a `CLAUDE_PASSWORD_STORE` override (informational) |
| Device key | Whether the app can keep its device key in the TPM: `/dev/tpmrm0` present and openable by this user, and a key under `~/.config/Claude/device-keys` (informational) |
| MCP config | JSON validity and server count |
| Node.js | Version (v20+ recommended for MCP servers) |
| Desktop entry | `.desktop` file presence |
| Disk space | Free space on the config partition |
| Cowork: KVM | `/dev/kvm` present and read-write |
| Cowork: vsock | `/dev/vhost-vsock` present |
| Cowork: QEMU stack | Arch-matched `qemu-system-*` on `PATH`, firmware at the officially probed paths, virtiofsd (off-PATH locations tolerated), plus a one-line readiness summary |
| Filename limit | `NAME_MAX` ≥ 200 under `~/.claude/projects` (catches eCryptfs) |
| Cowork daemon (2.x leftover) | Orphaned `cowork-vm-service.js` from a 2.x install still holding locks |
| Recent crashes | 3+ Electron coredumps in the last 7 days → GPU-FATAL pointer ([#583](https://github.com/aaddrick/claude-desktop-debian/issues/583)) |
| Log file | Launcher log size |

Setting `COWORK_VM_BACKEND=bwrap` additionally runs the diagnostics for the opt-in bubblewrap fallback (`patch_cowork_bwrap`, see [configuration.md](configuration.md#bubblewrap-fallback-cowork_vm_backendbwrap)).

When opening an issue, include the output of `--doctor` to help with diagnosis.

## Application Logs

Runtime logs are available at:
```
~/.cache/claude-desktop-debian/launcher.log
```

The file holds the launcher's own lines plus everything the app writes
to stdout/stderr for the session. It rotates at 5 MiB on the next
launch (`.1`, `.2` kept), and within a session the app's output is
bounded: runs of an identical line collapse to one copy plus
`[launcher] last line repeated N more times`, and after 20 MiB of
output a `[launcher] output cap ... reached` line is written and the
rest of the session's app output is dropped. Both markers in a bug
report mean the app was looping on that message.

### `launcher.log` is gigabytes in size

Builds before the [#864](https://github.com/aaddrick/claude-desktop-debian/issues/864)
fix had no in-session bound, so an app message stuck in a loop (a GPU
error, an IPC handler failure) could write tens of gigabytes before the
next launch rotated the file. Close Claude Desktop and delete the files;
nothing depends on them:

```bash
rm ~/.cache/claude-desktop-debian/launcher.log*
```

Then upgrade. If a current build still shows the `output cap` marker,
the message just above it is what was looping — worth an issue with
that line.

## Common Issues

### Window Scaling Issues

If the window doesn't scale correctly on first launch:
1. Right-click the Claude Desktop tray icon
2. Select "Quit" (do not force quit)
3. Restart the application

This allows the application to save display settings properly.

### Tray icon invisible on a dark panel (Linux Mint Cinnamon, etc.)

Upstream ships two Linux tray PNGs: `TrayIconLinux.png` (dark glyph for
light panels) and `TrayIconLinux-Dark.png` (light glyph for dark
panels). It picks between them from `nativeTheme.shouldUseDarkColors`
and a GNOME desktop check. Cinnamon often uses a **dark panel** while
GTK still reports a **light colour scheme**, so the black icon lands on
a dark gray tray ([#604](https://github.com/aaddrick/claude-desktop-debian/issues/604)).

Our launcher auto-detects Cinnamon themes whose panel styling is dark
(via `org.cinnamon.theme`) and sets `CLAUDE_TRAY_USE_DARK_ICON=1`; a
small asar patch threads that flag into upstream's existing selector.
Override manually if needed:

```bash
# force the light-on-dark icon (white glyph)
CLAUDE_TRAY_USE_DARK_ICON=1 claude-desktop-unofficial

# force the dark-on-light icon (black glyph)
CLAUDE_TRAY_USE_DARK_ICON=0 claude-desktop-unofficial
```

Persist either value in
`~/.config/claude-desktop-debian/environment`. `--doctor` reports which
mode is in effect (preset, Cinnamon auto-detect, or upstream default),
so include its output when reporting tray icon issues. Interim fix
pending [upstream #77170](https://github.com/anthropics/claude-code/issues/77170).

### Quick Entry only opens when Claude has focus (GNOME Wayland)

On GNOME Wayland, the default XWayland mode registers the hotkey (Ctrl+Alt+Space) as an X11 key grab. mutter ignores such grabs unless Claude already has focus. Route the hotkey through the XDG GlobalShortcuts portal instead:

1. Set `CLAUDE_USE_WAYLAND=1` in `~/.config/claude-desktop-debian/environment`, then quit Claude fully and relaunch it.
2. Accept the GNOME dialog that asks to allow Claude's global shortcut.
3. Check that GNOME recorded the binding:
   ```bash
   gsettings get org.gnome.settings-daemon.global-shortcuts applications
   ```
   The output should list `'com.anthropic.Claude'`.

On xdg-desktop-portal 1.20 and later (GNOME 50), the portal refuses an app id that has no installed `<id>.desktop` file. Chromium registers `com.anthropic.Claude`, while our packages install `claude-desktop-unofficial.desktop`. So on native Wayland the launcher writes a hidden `~/.local/share/applications/com.anthropic.Claude.desktop` when no system copy exists, and removes it once the official package provides one ([#805](https://github.com/aaddrick/claude-desktop-debian/issues/805)). If the dialog never appears, check `launcher.log` for `Wrote portal app-id entry`. `Left portal app-id entry … in place` means a `com.anthropic.Claude.desktop` the launcher did not write is already in `~/.local/share/applications`. The launcher replaces a dead copy that the official app left behind, but it never replaces anyone else's file, so check that one by hand.

wlroots compositors (Sway, Hyprland, Niri) and COSMIC ship no GlobalShortcuts portal backend, so the portal route does nothing there. See [configuration.md](configuration.md#wayland-support) for the `CLAUDE_USE_WAYLAND` values.

### Keyboard Input Doesn't Work (IBus / GTK Input Method)

If typing into the chat does nothing, characters get swallowed, or
dead-key sequences (e.g. ``` `e ``` → `è`) don't compose, your GTK
input module integration with the bundled GTK is broken.
Common symptoms:

- No characters appear when typing into any text field
- The first keystroke after focus is dropped, subsequent ones work
- CJK input methods (IBus, Fcitx) not engaging
- Compose key / dead-key sequences silently drop

**First step: run `claude-desktop-unofficial --doctor`.** It checks for the
common misconfigurations and prints fix commands inline:

- `ibus-gtk3` package missing while `GTK_IM_MODULE=ibus`
- GTK immodules cache stale (the active module isn't listed by
  `gtk-query-immodules-3.0`)
- XWayland session routing IBus through XIM (lossy for some IMEs —
  set `CLAUDE_USE_WAYLAND=1` to use native Wayland IME)
- Active value of `CLAUDE_GTK_IM_MODULE` if you've set the override

If `--doctor` is clean but input still misbehaves, switch the
launcher to a different GTK input module. Set `CLAUDE_GTK_IM_MODULE`
and Claude Desktop will propagate it as `GTK_IM_MODULE` to Electron
at startup:

```bash
# Bypass IBus entirely — uses the X Input Method (XIM) protocol
CLAUDE_GTK_IM_MODULE=xim claude-desktop-unofficial

# To make it persistent, export it from your shell profile:
# echo 'export CLAUDE_GTK_IM_MODULE=xim' >> ~/.profile
```

Valid values: anything your GTK installation supports (`xim`, `ibus`,
`fcitx`, `simple`, etc.). When the override is active, the launcher
logs a line to `~/.cache/claude-desktop-debian/launcher.log`:

```
GTK_IM_MODULE override: ibus -> xim (via CLAUDE_GTK_IM_MODULE)
```

**Trade-off:** `xim` is the lowest-common-denominator input module
and does not support advanced IME features like CJK candidate
windows or rich compose-key sequences. Only reach for it if your
real input method (IBus/Fcitx) is broken; if you depend on CJK or
compose, prefer fixing the IBus/Fcitx integration instead.

### Repeated Electron Crashes / GPU Process FATAL ([#583](https://github.com/aaddrick/claude-desktop-debian/issues/583))

If Claude Desktop crashes repeatedly on launch or shortly after,
the most common cause on Linux is the Chromium GPU process hitting
a FATAL exhaustion path. `claude-desktop-unofficial --doctor` surfaces this
when `systemd-coredump` shows 3+ Electron crashes in the last 7
days, pointing at this issue.

Two ways to disable hardware acceleration as a workaround:

1. **In-app:** Settings → toggle hardware acceleration off →
   restart Claude Desktop. Persists in the upstream config.
2. **Env var (headless / persists across reinstalls):** set
   `CLAUDE_DISABLE_GPU=1` in the environment before launching.

```bash
# One-off:
CLAUDE_DISABLE_GPU=1 claude-desktop-unofficial

# Persistent (shell profile):
echo 'export CLAUDE_DISABLE_GPU=1' >> ~/.profile
```

When `CLAUDE_DISABLE_GPU=1` is set, the launcher passes
`--disable-gpu` to the official binary
(see `scripts/launcher-common.sh`). This is the same flag
applied automatically inside XRDP sessions, where software
rendering is required regardless. Either signal is sufficient —
the launcher won't stack duplicate flags.

If the previous launch already died with the GPU-process FATAL
signature and `CLAUDE_DISABLE_GPU` is unset, the next launch
auto-applies the same flag and keeps it applied on subsequent
launches. Set `CLAUDE_DISABLE_GPU=0` to suppress the auto-fallback
when retesting hardware acceleration after a driver fix — any
explicitly set value suppresses it; only `1` forces the flag on.

**When to prefer which:** the in-app toggle is friendlier if you
can reach Settings without the app crashing. Reach for
`CLAUDE_DISABLE_GPU=1` when the app crashes before you can open
Settings, when running in environments with no GPU available
(XRDP, headless CI smoke tests, some VMs), or when you want the
behavior to persist across reinstalls and config resets.

Tracking issue: [#583](https://github.com/aaddrick/claude-desktop-debian/issues/583).

### `/var/log/syslog` grows to hundreds of GB on Ubuntu ([#582](https://github.com/aaddrick/claude-desktop-debian/issues/582))

On Ubuntu, every process crash is piped to apport, which writes a
multi-megabyte report under `/var/crash/`; `update-notifier-crash` then
emits journal lines that rsyslog forwards to `/var/log/syslog`. When an
Electron process crash-loops (the underlying crash is
[#583](https://github.com/aaddrick/claude-desktop-debian/issues/583)),
that feedback loop drives syslog to hundreds of gigabytes — one reporter
measured 190 GB. The crashing process shows up as `update-notifier-crash`
in the journal, not `claude-desktop`, which is why it is easy to miss.

The `.deb` package ships an apport blacklist
(`/etc/apport/blacklist.d/claude-desktop-unofficial`) that breaks the
loop for the Electron ELF and the crashpad handler, without disabling
apport for anything else. Nothing to configure on a current install.

On an **older build that predates this fix**, stop the growth by
blacklisting the binary yourself, then reclaim the space:

```bash
echo /usr/lib/claude-desktop-unofficial/claude-desktop \
  | sudo tee /etc/apport/blacklist.d/claude-desktop-unofficial
sudo rm -f /var/crash/_usr_lib_claude-desktop*.crash
sudo truncate -s 0 /var/log/syslog
```

apport reads the blacklist on every crash, so no service restart is
needed; deleting the reports already under `/var/crash/` stops
`update-notifier-crash` re-processing them.

The trade-off is that apport's "send a crash report" dialog no longer
fires for Claude Desktop. Those reports go to errors.ubuntu.com, not to
this project, so nothing is lost. Fedora (abrt) and the AppImage are
unaffected — apport is Debian/Ubuntu-only.

### Black screen on Fedora KDE with Intel Iris Xe ([#706](https://github.com/aaddrick/claude-desktop-debian/issues/706))

If the window opens but renders entirely black on Fedora KDE with
Intel Iris Xe graphics (TigerLake-LP GT2), force Mesa's reference
software rasterizer:

```bash
MESA_LOADER_DRIVER_OVERRIDE=softpipe claude-desktop-unofficial
```

The failing launch logs this signature in
`~/.cache/claude-desktop-debian/launcher.log`:

```
KMS: DRM_IOCTL_MODE_CREATE_DUMB failed: Permission denied
```

**Try the faster fallbacks first.** softpipe renders everything on
the CPU with no acceleration of any kind and is noticeably slow.
Before reaching for it:

1. `CLAUDE_DISABLE_GPU=1 claude-desktop-unofficial` — disables
   hardware acceleration entirely (see the previous section).
2. `LIBGL_ALWAYS_SOFTWARE=1 claude-desktop-unofficial` — selects llvmpipe,
   Mesa's supported software fallback, several times faster than
   softpipe.

Use `MESA_LOADER_DRIVER_OVERRIDE=softpipe` only if
`LIBGL_ALWAYS_SOFTWARE=1` also produces a black screen. To make it
persistent:

```bash
echo 'export MESA_LOADER_DRIVER_OVERRIDE=softpipe' >> ~/.profile
```

Tracking issue:
[#706](https://github.com/aaddrick/claude-desktop-debian/issues/706).
Credit: workaround discovered and confirmed by
[@dubreal](https://github.com/dubreal) while diagnosing
[#593](https://github.com/aaddrick/claude-desktop-debian/issues/593)
and
[#599](https://github.com/aaddrick/claude-desktop-debian/pull/599).

### AppImage Sandbox Warning

The AppImage runs from a FUSE mount, which is `nosuid`, so Electron's setuid `chrome-sandbox` helper can't work there. Chromium falls back to its user-namespace sandbox, which needs no setuid bit, and the AppImage keeps the sandbox on wherever unprivileged user namespaces are available.

The launcher passes `--no-sandbox` only when they aren't, because Chromium would otherwise abort on launch:

- `user.max_user_namespaces` is `0`, or the kernel has no user-namespace support
- `kernel.unprivileged_userns_clone` is `0` (Debian, linux-hardened)
- `kernel.apparmor_restrict_unprivileged_userns` is `1` (Ubuntu 24.04+). The `.deb` gets an AppArmor profile for its own binary, but the AppImage's mount path changes every run, so no profile can cover it.
- Creating a user namespace fails anyway, for example under a container's seccomp profile (Docker, distrobox, toolbox). When the settings above look fine, the launcher tries to create the namespaces Chromium needs with `unshare`; without `unshare`, it goes by the settings alone.

Running the AppImage with `--doctor` reports which applies, and the launcher log records it. `CLAUDE_FORCE_SANDBOX=1` skips the check and keeps the sandbox on, which only helps if the check is wrong for your system. On those hosts, the `.deb` and `.rpm` can still sandbox through the setuid `chrome-sandbox` helper.

### Claude Desktop crashes immediately on launch (Ubuntu 24.04+, AppArmor blocks user namespaces)

The `.deb` handles this automatically — this section is for the rare case
where it doesn't. Ubuntu 24.04+ sets
`apparmor_restrict_unprivileged_userns=1`, blocking the user namespaces
Chromium's sandbox needs, which kills the app on startup before any window
appears. The deb's `postinst` installs a scoped AppArmor profile
(`/etc/apparmor.d/claude-desktop-unofficial`) that grants `userns` to the official
Electron binary only — exactly as the `google-chrome`, `code`, and `slack`
packages do — so a normal install needs no action. (X11 sessions only:
on Wayland the deb launcher runs with `--no-sandbox`, and AppImage builds
pass it whenever this restriction is on, so neither can hit this crash.)

You only need to act if the app still crashes on launch with:

- `FATAL:sandbox/linux/services/credentials.cc:131] Check failed: . :
  Permission denied (13)` in
  `~/.cache/claude-desktop-debian/launcher.log` (the line number varies by
  Electron version), and
- a `Trace/breakpoint trap` / core dump (exit code 133).

Run `sudo claude-desktop-unofficial --doctor` first — the **User namespaces** check
reports whether the profile is actually loaded into the kernel (reading the
loaded set needs root; without `sudo` it can only confirm the profile is
present on disk). To (re)install it manually:

```bash
sudo tee /etc/apparmor.d/claude-desktop-unofficial <<'EOF'
abi <abi/4.0>,
include <tunables/global>

profile claude-desktop-unofficial /usr/lib/claude-desktop-unofficial/claude-desktop flags=(unconfined) {
    userns,

    include if exists <local/claude-desktop-unofficial>
}
EOF

sudo apparmor_parser -r /etc/apparmor.d/claude-desktop-unofficial
```

To customize the profile on a `.deb` install, put overrides in
`/etc/apparmor.d/local/claude-desktop-unofficial` — they survive upgrades; direct
edits to the managed profile are rewritten by the `postinst` on every
upgrade (a profile without the package's marker header is treated as
hand-made and preserved instead).

Don't use `--no-sandbox` as a permanent fix on the `.deb` — it disables the
Chromium sandbox entirely, which the package is built to keep.

**Security note:** the profile grants the unconfined profile plus the
`userns` capability to the official Electron binary only, not system-wide —
narrower than relaxing `kernel.apparmor_restrict_unprivileged_userns`
globally, which would lift the restriction for every program on the host.
Review against your threat model before applying.

### Cowork unavailable (doctor: "Cowork: unavailable until the KVM stack is complete")

Cowork on the official Linux client is KVM-only — there is no bubblewrap or
host-direct fallback. If Cowork won't start, run
`claude-desktop-unofficial --doctor`;
the Cowork Mode section reports each missing piece with a fix:

- **`/dev/kvm` not present** — enable hardware virtualization (VT-x/AMD-V)
  in your BIOS/UEFI, then `sudo modprobe kvm`.
- **`/dev/kvm` not read-write** — `sudo usermod -aG kvm $USER`, then log
  out and back in.
- **`/dev/vhost-vsock` missing** — `sudo modprobe vhost_vsock`; persist
  with `echo vhost_vsock | sudo tee /etc/modules-load.d/vhost_vsock.conf`.
- **`qemu-system-x86_64` (or `qemu-system-aarch64`) not on PATH** —
  install your distro's QEMU/KVM packages; the doctor prints the exact
  command.
- **Firmware missing at the probed paths** — the official client hardcodes
  its firmware probe list (`/usr/share/OVMF/OVMF_CODE_4M.fd`,
  `/usr/share/OVMF/OVMF_CODE.fd`; arm64: `/usr/share/AAVMF/AAVMF_CODE.fd`)
  with no env override, so edk2 firmware installed elsewhere is not found.
  It also derives the VARS template by swapping `CODE` for `VARS` in the
  path it found, so the matching `OVMF_VARS*.fd` must sit beside it.
  Our RPM package's `%post` links a matching CODE/VARS pair
  automatically (CW-1); on other layouts, symlink both files by hand
  (for example `OVMF_CODE.fd` and `OVMF_VARS.fd` in `/usr/share/OVMF/`).
  `--doctor` warns when the VARS file is missing.
- **virtiofsd not found** — install it (Debian/Ubuntu:
  `qemu-system-common`; Fedora: `virtiofsd`).

### Cowork: virtiofsd not found (Fedora/RHEL)

On Fedora and RHEL, `virtiofsd` installs to `/usr/libexec/virtiofsd`, which
is outside `$PATH`. The `--doctor` check searches the well-known off-PATH
locations (`/usr/libexec/virtiofsd`, `/usr/lib/qemu/virtiofsd`,
`/usr/lib/virtiofsd`) and reports `found at ... (not on PATH)` in that case.
The official client's virtiofsd spawn semantics haven't been verified
against those off-PATH locations — if the doctor finds virtiofsd off PATH
but Cowork still fails to start a VM, put it on `PATH`:

```bash
sudo ln -s /usr/libexec/virtiofsd /usr/local/bin/virtiofsd
```

### Cowork: cross-device link error on Fedora tmpfs /tmp

On Fedora, `/tmp` is a tmpfs by default. VM bundle downloads may fail with `EXDEV: cross-device link not permitted` when moving files from `/tmp` to `~/.config/Claude/`. This was reported against the 2.x backend and has not been re-verified against the official client; if you hit it:

**Fix:** Set `TMPDIR` to a directory on the same filesystem:

```bash
mkdir -p ~/.config/Claude/tmp
TMPDIR=~/.config/Claude/tmp claude-desktop-unofficial
```

Or add `TMPDIR=%h/.config/Claude/tmp` to the `Exec=` line in your `.desktop` file.

### Cowork on Ubuntu 24.04+: bwrap fallback probe fails

This applies **only** to the opt-in bubblewrap fallback
(`COWORK_VM_BACKEND=bwrap`, see
[configuration.md](configuration.md#bubblewrap-fallback-cowork_vm_backendbwrap)).
The default Cowork backend is KVM and is not affected by the user-namespace
restriction below. On Debian and Ubuntu with working KVM you don't need the
fallback at all: Anthropic's
[official package](https://code.claude.com/docs/en/desktop-linux) supports
Ubuntu 22.04+ and Debian 12+ and runs Cowork in its KVM VM.

Ubuntu 24.04+ sets `apparmor_restrict_unprivileged_userns=1`, which blocks
the user namespaces bwrap needs. Whether the fallback works depends on how
Claude is installed:

| Install | Ubuntu 24.04 | Ubuntu 26.04 |
|---------|--------------|--------------|
| `.deb` | works, no extra profile | works, no extra profile |
| AppImage | needs the system-wide profile below | works, no extra profile |

**`.deb`:** the package's `/etc/apparmor.d/claude-desktop-unofficial`
profile is attached to the Electron binary, and the fallback daemon and the
`bwrap` it spawns inherit it, so their user namespaces are allowed. The
doctor's `bubblewrap: sandbox probe` runs from your shell, outside that
profile, so it can still report a failure on a `.deb` install; the daemon
the app starts is not affected.

**Ubuntu 26.04 and later:** Ubuntu loads its own `bwrap-userns-restrict`
profile by default, which lets `/usr/bin/bwrap` create the namespace for any
caller, AppImage included.

**AppImage on Ubuntu 24.04:** the AppImage runs from a different
`/tmp/.mount_claudeXXXXXX/…` path every launch, so no AppArmor profile can
be attached to it, and the fallback fails with `bwrap: setting up uid map:
Permission denied`. The only workaround attaches a profile to the
**shared** `/usr/bin/bwrap` binary, which grants `userns` to *every*
program on the host that runs bwrap through that same path — Flatpak,
Steam, your own scripts — not just Claude:

```bash
sudo tee /etc/apparmor.d/bwrap <<'EOF'
abi <abi/4.0>,
include <tunables/global>

profile bwrap /usr/bin/bwrap flags=(unconfined) {
    userns,

    include if exists <local/bwrap>
}
EOF

sudo apparmor_parser -r /etc/apparmor.d/bwrap
```

Review that blast radius against your threat model before applying it.
`.deb` users don't need it, and on Ubuntu 26.04 it has no effect after a
reboot: it uses the same profile name, `bwrap`, as Ubuntu's own
`bwrap-userns-restrict`, and Ubuntu's copy is the one loaded after boot.

**Why the AppImage case can't be scoped to Claude:** the per-application
AppArmor pattern that opam and Apptainer use (see
[opam's profile](https://gitlab.com/apparmor/apparmor/-/blob/master/profiles/apparmor.d/opam)
and [Apptainer#2262](https://github.com/apptainer/apptainer/pull/2262))
attaches `flags=(unconfined)` to a binary at a fixed path. An AppImage has
no fixed path to attach to, which is also why it runs with `--no-sandbox`
while the restriction is on (see
["AppImage Sandbox Warning"](#appimage-sandbox-warning)).

This only affects launches that opt into `COWORK_VM_BACKEND=bwrap` — the
default KVM backend never spawns bwrap and is unaffected either way.

No package ships a bwrap profile as of v3.0.0+. The deb's `postrm` removes
the 2.x-era `/etc/apparmor.d/claude-desktop-bwrap` leftover (and a
`claude-desktop-unofficial-bwrap` sibling, if one exists) on purge, and
since [#825](https://github.com/aaddrick/claude-desktop-debian/pull/825)
`postinst` also clears it on upgrade — `postrm` alone never fired on that
path, so the leftover used to survive indefinitely. See
["Blank icons / unloggable GDM greeter after upgrading to Ubuntu
26.04"](#blank-icons--unloggable-gdm-greeter-after-upgrading-to-ubuntu-2604)
if you are already in that state.

**Credit:** [@hfyeh](https://github.com/hfyeh)
([#351](https://github.com/aaddrick/claude-desktop-debian/issues/351)) for
the original profile workaround;
[@slovdahl](https://github.com/slovdahl) for flagging the system-wide
over-scope and the opam/Apptainer precedent, in
[PR #434](https://github.com/aaddrick/claude-desktop-debian/pull/434#issuecomment-4352273336)
(tracked in [#542](https://github.com/aaddrick/claude-desktop-debian/issues/542)).

### Blank icons / unloggable GDM greeter after upgrading to Ubuntu 26.04

Tracked in
[#542](https://github.com/aaddrick/claude-desktop-debian/issues/542).

**Symptoms, all at once, immediately after an Ubuntu release upgrade:**

- the GDM greeter shows text and buttons but **no user list, no
  background, and no icons**, so there is no way to log in graphically;
- `gnome-terminal` does not open — `gnome-terminal-server` aborts with a
  GTK assertion at `gtkiconhelper.c` while loading `image-missing.png`;
- icons are blank across the shell and in GTK apps;
- gnome-keyring never shows its password prompt, so passphrase-protected
  ssh keys stop working (`agent refused operation`).

**Cause.** A 2.x-era install of this package left
`/etc/apparmor.d/claude-desktop-bwrap` behind, which attaches a profile to
the shared `/usr/bin/bwrap`. Ubuntu's own `bwrap-userns-restrict` claims
the same path, so AppArmor resolves neither and bwrap falls through to
`unprivileged_userns`. GNOME 47+ decodes every image through glycin inside
a bwrap sandbox, so nothing that is an image can load. The profile is inert
on Ubuntu 24.04 (no glycin), which is why it only breaks at upgrade time
and why nothing points at Claude Desktop.

**Confirm it** from a TTY (`Ctrl+Alt+F3`):

```bash
journalctl -b | grep -c 'conflicting profile attachments'   # non-zero
ls /etc/apparmor.d/claude-desktop-bwrap                     # exists
```

**Fix:**

```bash
sudo apparmor_parser -R /etc/apparmor.d/claude-desktop-bwrap
sudo rm /etc/apparmor.d/claude-desktop-bwrap
sudo systemctl restart gdm
```

`apparmor_parser -R` is required in addition to the delete. Removing the
file alone leaves the profile loaded in the kernel, so the conflict —
and the broken desktop — survives until the next reboot.

Upgrading the package fixes this going forward: `postinst` clears the
leftover as of
[#825](https://github.com/aaddrick/claude-desktop-debian/pull/825). Keep
`/etc/apparmor.d/claude-desktop` (and
`/etc/apparmor.d/claude-desktop-unofficial`) — those attach to this
application's own binary and are correct.

### Cowork: ENAMETOOLONG on encrypted home (eCryptfs)

Cowork sessions can fail with an opaque `ENAMETOOLONG` error when
`$HOME` is on a filesystem with a short filename limit. The common
case is **eCryptfs** — the legacy "encrypted home" option on older
Ubuntu and Linux Mint installs, which caps individual filenames at
143 chars because of filename-encryption overhead. Standard
filesystems (ext4, btrfs, xfs, zfs) cap at 255 chars and are fine.

**Why it happens:** Claude Code creates one directory per session
under `~/.claude/projects/`, named after the sanitized host CWD. For
cowork sessions the host CWD is the deeply nested outputs dir under
`~/.config/Claude/local-agent-mode-sessions/<accountId>/<orgId>/local_<uuid>/outputs`,
which sanitizes to ~180 chars — fits ext4 but exceeds the eCryptfs
143-char ceiling.

**Diagnosis:** `claude-desktop-unofficial --doctor` detects this automatically
and emits a `[WARN] Filename limit: NAME_MAX=143…` line, plus an
eCryptfs-specific hint when the filesystem type matches. You can
also check by hand:

```bash
df -T $HOME              # look for type "ecryptfs"
getconf NAME_MAX $HOME   # eCryptfs reports 143; ext4 reports 255
```

**Workaround:** move Claude's data onto a separate LUKS-encrypted
ext4 volume (NAME_MAX = 255) and symlink the original paths back.
`~/.claude/` is the critical one — that's where Claude Code creates
the long-named per-session dirs that overflow the limit — and
`~/.config/Claude/` plus `~/.cache/claude-desktop-debian/` are
relocated alongside it so all Claude state lives on the same volume.
This keeps the data encrypted at rest while sidestepping the
eCryptfs filename-length cap.

```bash
# 1. Create a 2 GB LUKS container
sudo dd if=/dev/urandom of=/opt/claude-secure.img bs=1M count=2048 \
    status=progress
sudo cryptsetup luksFormat /opt/claude-secure.img
sudo cryptsetup open /opt/claude-secure.img claude-secure
sudo mkfs.ext4 /dev/mapper/claude-secure

# 2. Mount and move Claude's data in
sudo mkdir -p /mnt/claude-secure
sudo mount /dev/mapper/claude-secure /mnt/claude-secure
sudo chown "$USER:$USER" /mnt/claude-secure

mv ~/.config/Claude /mnt/claude-secure/Claude-config
mv ~/.cache/claude-desktop-debian /mnt/claude-secure/claude-cache
# ~/.claude may not exist yet on a fresh install — create the target
# either way so the symlink below resolves.
if [ -e ~/.claude ]; then
    mv ~/.claude /mnt/claude-secure/claude-home
else
    mkdir -p /mnt/claude-secure/claude-home
fi

ln -s /mnt/claude-secure/Claude-config ~/.config/Claude
ln -s /mnt/claude-secure/claude-cache ~/.cache/claude-desktop-debian
ln -s /mnt/claude-secure/claude-home ~/.claude

# 3. Verify the filename limit and the symlinks
getconf NAME_MAX /mnt/claude-secure   # should print 255
mountpoint /mnt/claude-secure         # confirms the volume is mounted
readlink ~/.claude                    # /mnt/claude-secure/claude-home
readlink ~/.config/Claude             # /mnt/claude-secure/Claude-config
```

**If you've set `CLAUDE_CONFIG_DIR`** (or otherwise reconfigured
Claude Code to use a directory other than `~/.claude/`), the
`~/.claude` symlink above doesn't apply — adapt the path to wherever
your Claude Code config actually lives. The constraint is the same:
the directory tree where Claude Code creates per-session project
dirs must sit on a filesystem with `NAME_MAX` ≥ ~200.

**Auto-mount at login** with `pam_mount` so the volume unlocks
without a manual `cryptsetup open`:

```bash
sudo apt install libpam-mount
```

Add a `<volume>` entry to `/etc/security/pam_mount.conf.xml`
(replace `YOUR_USERNAME` with your login name):

```xml
<volume user="YOUR_USERNAME" fstype="crypt"
        path="/opt/claude-secure.img"
        mountpoint="/mnt/claude-secure"
        options="" />
```

`libpam-mount` registers itself with `/etc/pam.d/common-auth` and
`/etc/pam.d/common-session` automatically on install.

**Notes:**
- Tested on Linux Mint with LightDM as the display manager.
- **LUKS passphrase tradeoff:** for `pam_mount` to unlock silently
  at login the LUKS passphrase must match your login password. That
  means one compromise unlocks both your session and the encrypted
  volume — equivalent to the threat surface eCryptfs already had,
  but worth a deliberate choice. Use a distinct LUKS passphrase if
  you'd rather be prompted on each unlock.
- **Confidentiality posture vs eCryptfs.** The LUKS image lives at
  `/opt/claude-secure.img`, outside `$HOME` and outside whatever
  encryption envelope eCryptfs gives you. If `pam_mount` ever fails
  silently — wrong passphrase, mount race at login, profile error —
  Claude won't start (the symlink targets won't exist), so writes
  fail loudly rather than landing on plaintext disk. Verify with
  `mountpoint /mnt/claude-secure` after login if you're unsure.
- 2 GB is a conservative starting size; the Claude config
  directory can exceed 500 MB once cowork session history
  accumulates. Resize if needed.
- This is a system-wide change that affects login flow — review
  the pam_mount config against your threat model before applying.

Credit: reported with detailed `--doctor` output by
[@michelsfun](https://github.com/michelsfun); LUKS-volume workaround
contributed by [@proffalken](https://github.com/proffalken) in
[#590](https://github.com/aaddrick/claude-desktop-debian/issues/590).

### Autostart ("Run on startup") launches without launcher policy

When "Run on startup" is enabled, the official app writes its own XDG
autostart entry pointing `Exec=` at the raw Electron binary (or, under
AppImage, at the ephemeral `/tmp/.mount_claude*` path, which breaks
entirely after the image unmounts). A login-time launch through that entry
bypasses every launcher policy — Wayland backend selection, GPU-crash
recovery, `--class`, `CLAUDE_PASSWORD_STORE`.

**Fix:** launch Claude Desktop manually once. The launcher rewrites the
autostart entry's `Exec=` to point at itself
(`/usr/bin/claude-desktop-unofficial`, or the AppImage path) on every
start (AUTO-1, `heal_autostart_entry` in
`scripts/launcher-common.sh`). The heal repeats per launch because the
app rewrites the entry each time the Settings toggle is switched on; the
toggle itself keeps working, since upstream's is-enabled check reads only
file existence, never the `Exec` content. Entries pointing at a
hand-rolled wrapper are left alone.

### "Send to Claude" has no icon, or does nothing after Claude quits

The official app adds two file-manager items on every start: **Send to
Claude** (files) and **Open in Claude Code** (folders; in Dolphin it
sits under the **Actions** submenu). It writes them as Nautilus scripts
in `~/.local/share/nautilus/scripts/` and KDE service menus in
`~/.local/share/kio/servicemenus/` (and `kservices5/ServiceMenus/`),
marked `X-Claude-Generated=true`. Each one runs the app's own
executable and uses `Icon=claude-desktop`, which assumes the official
package's layout:

- Under the AppImage the executable is the ephemeral
  `/tmp/.mount_claude*` path. Once the app quits, Send to Claude
  silently does nothing, and Open in Claude Code still shows in Dolphin
  but runs a command that no longer exists.
- On the deb and rpm, a click while the app is closed starts the bare
  Electron binary and skips the launcher.
- Only Anthropic's package installs an icon named `claude-desktop`;
  ours install it under their own name, so the items show no logo.

**Fix:** start and quit Claude once through the launcher. Before launch
and again after the app exits, the launcher repoints these entries at
itself (`/usr/bin/claude-desktop-unofficial`, or the AppImage path) and
installs `claude-desktop.png` into
`~/.local/share/icons/hicolor/256x256/apps/` when no system icon has
that name (FM-1, `heal_file_manager_entries` in
`scripts/launcher-common.sh`). Entries that point at the official
package's binary while it is installed are left alone. `--doctor`
reports the entries and the icon under "File-manager entries".

**After uninstalling**, these entries stay: the app wrote them into your
home directory, no package owns them, and the app removes them only when
the feature is turned off in its settings. Dolphin keeps listing them
(KF6 service menus ignore a missing `TryExec`), but they no longer do
anything. Delete them by hand:

```bash
rm -f ~/.local/share/nautilus/scripts/{'Send to Claude','Open in Claude Code'} \
	~/.local/share/{kio/servicemenus,kservices5/ServiceMenus}/com.anthropic.Claude.{SendTo,OpenInCode}.desktop \
	~/.local/share/icons/hicolor/256x256/apps/claude-desktop.png
```

The script names are localized, so on a non-English desktop list
`~/.local/share/nautilus/scripts/` and remove the files that contain
`X-Claude-Generated=true`.

### `enclave key unavailable` / `device_id keyless` in `main.log` on a machine with a TPM ([#913](https://github.com/aaddrick/claude-desktop-debian/issues/913))

The official app keeps a per-device key in the TPM when it can open `/dev/tpmrm0`, and registers as a keyless device when it can't. Most distros ship that device as group `tss`, mode `0660`, with no desktop user in the group, so a machine with a working TPM still logs:

```
[device-registry] enclave key unavailable — refusing to resolve row-PK
[remote-tools-device] connect frame sent: device_id keyless (row_pk_enclave)
```

`claude-desktop-unofficial --doctor` reports this as `Device key: /dev/tpmrm0 exists but this user cannot open it`. To give the app access:

```bash
ls -l /dev/tpmrm0              # confirm the group (usually tss)
sudo usermod -aG tss "$USER"
```

Then:

1. **Reboot.** Logging out is not always enough: with lingering enabled (`loginctl show-user "$USER" -p Linger`), the `systemd --user` manager started at boot keeps the old group list and the desktop session inherits it. Check with `id -nG` after logging back in.
2. **Sign out of Claude and sign in again.** The key is only created at a fresh sign-in; restarting with the cached session stays keyless.

Afterwards `~/.config/Claude/device-keys/<hash>.tpm2` exists and the log reads `connect frame sent: device_id keyed`.

Membership of `tss` lets every program you run talk to the TPM, so treat it as a deliberate choice; the packages and the launcher never change it for you. If `/dev/tpmrm0` is missing, the firmware TPM (fTPM / PTT) may be disabled in the BIOS setup.

Whether a keyed device also stops the roughly daily forced re-login reported in #913 is not confirmed yet. That sign-out is a server decision (`session_stale_relogin`) and also affects the stock official package, so a keyless device is not a packaging fault either way.

### "Update available" banner in the sidebar does nothing when clicked ([#973](https://github.com/aaddrick/claude-desktop-debian/issues/973))

The banner is accurate and the click is inert by design: on Linux the app leaves updates to the package manager, and `~/.config/Claude/logs/main.log` says so at every start:

```
[updater] Linux: in-app updater off (updates via apt)
```

About 30 seconds after start and then once an hour, the app reads the `Packages` index of Anthropic's official APT pool and shows the banner when that pool has a newer `claude-desktop` than the one running. Anthropic's own package behaves the same way. With this project's packages you see it in two situations:

- **Upstream has released and this repo has not caught up yet.** The repackaged build normally follows within a few hours; until then there is nothing to install.
- **The repackaged build is out and you have not upgraded,** or you upgraded without restarting the app.

To clear it, upgrade and restart Claude:

```bash
sudo apt update && sudo apt upgrade     # Debian/Ubuntu
sudo dnf upgrade --refresh              # Fedora/RHEL
```

AppImage users download the newest release, or let Gear Lever update it.

`claude-desktop-unofficial --doctor` reports the same condition as `Version drift: official pool has X, this install packages Y`. If the doctor shows no drift after an upgrade and a restart and the banner is still there, open an issue with the doctor output.

To hide the banner instead, turn on Claude Desktop's own `disableAutoUpdates` setting ([#1018](https://github.com/aaddrick/claude-desktop-debian/issues/1018)). It also stops the app's background Claude Code updates and its browser extension update checks, so the packages do not set it for you. If `/etc/claude-desktop/managed-settings.json` already exists, add the key to it by hand; this command replaces the file:

```bash
sudo install -d -m 755 /etc/claude-desktop
echo '{"disableAutoUpdates": true}' |
	sudo install -m 644 /dev/stdin /etc/claude-desktop/managed-settings.json
```

Then restart Claude. The app ignores the file unless both it and `/etc/claude-desktop` are owned by root and not writable by group or others. The official package reads the same file, so the setting applies to both if you have both installed. To undo it, remove the key and restart.

### MDM org plugins disappeared after upgrading to v3.3.22 ([#1002](https://github.com/aaddrick/claude-desktop-debian/issues/1002))

The app reads org plugins from `/etc/claude-desktop/org-plugins`. Up to v3.3.21 this project patched in its own path, `/etc/claude/org-plugins`; Claude Desktop 18.35363.2 ships a Linux path of its own, so the patch was retired and nothing reads the old directory. `--doctor` names the plugins that were left behind:

```
[WARN] Org plugins: 1 entry is in /etc/claude/org-plugins, which the app no longer reads
       Not in /etc/claude-desktop/org-plugins: acme-tools
       Since Claude Desktop 18.35363.2 the app reads /etc/claude-desktop/org-plugins instead.
       Fix: sudo mkdir -p /etc/claude-desktop/org-plugins && sudo cp -a /etc/claude/org-plugins/. /etc/claude-desktop/org-plugins/
            then remove /etc/claude/org-plugins once the plugins show up
```

Copy them across, restart Claude Desktop, then remove the old directory once the plugins show up:

```bash
sudo mkdir -p /etc/claude-desktop/org-plugins
sudo cp -a /etc/claude/org-plugins/. /etc/claude-desktop/org-plugins/
```

### Authentication Errors (401)

If you encounter recurring "API Error: 401" messages after periods of inactivity, the cached OAuth token may need to be cleared. This is an upstream application issue reported in [#156](https://github.com/aaddrick/claude-desktop-debian/issues/156).

To fix manually (credit: [MrEdwards007](https://github.com/MrEdwards007)):

1. Close Claude Desktop completely
2. Edit `~/.config/Claude/config.json`
3. Remove the line containing `"oauth:tokenCache"` (and any trailing comma if needed)
4. Save the file and restart Claude Desktop
5. Log in again when prompted

A scripted solution is also available at the bottom of [this comment](https://github.com/aaddrick/claude-desktop-debian/issues/156#issuecomment-2682547498).

### trying to overwrite '/usr/share/metainfo/io.github.aaddrick.claude-desktop-debian.metainfo.xml', which is also in package claude-desktop ([#769](https://github.com/aaddrick/claude-desktop-debian/issues/769))

`apt install` / `dpkg -i` fails with that `trying to overwrite`
message, or `dnf install` / `rpm -i` fails with `file
/usr/share/metainfo/io.github.aaddrick.claude-desktop-debian.metainfo.xml
... conflicts between attempted installs`.

The other package is a **pre-rename build of this project itself** —
never Anthropic's official `claude-desktop` package, which ships no
AppStream metainfo file at all and can never own that path. Before
this fix, releases at Claude ≥ `1.16000` (for example
`v2.0.22+claude1.18286.0`) hardcoded the installed metainfo filename
to the frozen AppStream ID instead of deriving it from the package
name, so it did not follow the `claude-desktop` →
`claude-desktop-unofficial` rename and stayed byte-shared between the
old and new package names.

A version at or above `1.16000` does **not** prove the conflicting
`claude-desktop` package is Anthropic's official build in this
specific case — that version-number heuristic does not apply here.
Instead, check which package actually owns the metainfo file:

```bash
dpkg -L claude-desktop | grep metainfo   # rpm -ql claude-desktop on Fedora
```

If that lists
`.../io.github.aaddrick.claude-desktop-debian.metainfo.xml`, the
installed `claude-desktop` is this project's own pre-rename build and
is safe to remove:

```bash
sudo apt remove claude-desktop   # sudo dnf remove claude-desktop
```

Then install `claude-desktop-unofficial` as usual. Releases built
after this fix ships no longer share this path with either package,
so the conflict cannot recur.

## Uninstallation

### For APT repository installations (Debian/Ubuntu)

```bash
# Remove package
sudo apt remove claude-desktop-unofficial

# Remove the repository and GPG key
sudo rm /etc/apt/sources.list.d/claude-desktop-unofficial.list
sudo rm /usr/share/keyrings/claude-desktop-unofficial.gpg
```

### For DNF repository installations (Fedora/RHEL)

```bash
# Remove package
sudo dnf remove claude-desktop-unofficial

# Remove the repository
sudo rm /etc/yum.repos.d/claude-desktop-unofficial.repo
```

### For legacy pre-rename installations (`claude-desktop` from this project)

Installs from before the rename to `claude-desktop-unofficial` used the
package name `claude-desktop` — the same name Anthropic's official
package uses. Check whose package you have before removing anything:

```bash
dpkg -s claude-desktop | grep '^Version:'   # rpm -q claude-desktop on Fedora
```

A version below `1.16000` is this project's legacy package; remove it
with `sudo apt remove claude-desktop` (or `sudo dnf remove
claude-desktop`). A version of `1.17377.1` or higher is **Anthropic's
official package** — leave it alone unless you mean to uninstall the
official app too.

### For legacy AUR installations (`claude-desktop-appimage`)

This project no longer publishes to the AUR
([#817](https://github.com/aaddrick/claude-desktop-debian/issues/817)),
so an installed `claude-desktop-appimage` gets no further updates:

```bash
sudo pacman -R claude-desktop-appimage
```

### For .deb packages (manual install)

```bash
# Remove package
sudo apt remove claude-desktop-unofficial
# Or: sudo dpkg -r claude-desktop-unofficial

# Remove package and configuration
sudo dpkg -P claude-desktop-unofficial
```

### For .rpm packages

```bash
# Remove package
sudo dnf remove claude-desktop-unofficial
# Or: sudo rpm -e claude-desktop-unofficial
```

### For AppImages

1. Delete the `.AppImage` file
2. Remove the `.desktop` file from `~/.local/share/applications/`
3. If using Gear Lever, use its uninstall option

### Remove user configuration (all formats)

```bash
rm -rf ~/.config/Claude
```
