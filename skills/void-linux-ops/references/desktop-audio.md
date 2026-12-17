# Desktop, Audio and XDG on Void Linux

## Build and install a desktop app from source (Qt/CMake)

```sh
sudo xbps-install -S cmake gcc make qt6-base-devel qt6-declarative-devel \
  qt6-multimedia-devel taglib-devel ffmpeg6 ffplay6
rm -rf build && mkdir build && cd build
cmake .. -DCMAKE_BUILD_TYPE=Release && cmake --build . -j$(nproc)
```

Stale `CMakeCache.txt` from another source dir → delete `build/`.

Install for XFCE menu integration:

```sh
sudo install -Dm755 build/app /usr/local/bin/AppName
sudo install -Dm644 data/App.desktop /usr/share/applications/AppName.desktop
sudo install -Dm644 data/icon.png /usr/share/icons/hicolor/256x256/apps/com.dev.AppName.png
sudo gtk-update-icon-cache /usr/share/icons/hicolor/
```

`.desktop` rules:

```ini
[Desktop Entry]
Type=Application
Name=App Name
Exec=BinaryName              # absolute path if not in PATH
Icon=com.dev.AppName         # filename WITHOUT extension
Categories=AudioVideo;Audio;Player;
Terminal=false
StartupNotify=true
```

- Categories map to XFCE menu: `AudioVideo` → Multimedia, `Audio`, `Player`,
  `Office`, `Development`, `Graphics`, `Network`.
- App is discovered automatically by xfce4-appfinder/whisker/panel; if the menu
  does not refresh: `xfce4-panel -r`.
- Verify with `desktop-file-validate` and `update-desktop-database` for per-user
  entries.

## Per-user install (AppImage, .deb payload, vendor tarball)

An AppImage never installs itself:

```sh
mkdir -p ~/Applications && cp -f App-<ver>.AppImage ~/Applications/
chmod +x ~/Applications/App-<ver>.AppImage
ln -sfn ~/Applications/App-<ver>.AppImage ~/Applications/App.AppImage
./App.AppImage --appimage-extract '*.desktop'
./App.AppImage --appimage-extract 'usr/share/icons'
xdg-icon-resource install --novendor --context apps --size 256 <icon.png> app
update-desktop-database ~/.local/share/applications
gtk-update-icon-cache -f -t ~/.local/share/icons/hicolor
```

- Never point `Exec=` at `~/Downloads`; use a stable dir plus a versionless
  symlink.
- The launcher runs without a shell: env vars from `.profile` are NOT applied,
  put them in the `.desktop` `Exec=` line.
- Keep `StartupWMClass=` equal to the real window class or the dock shows a
  second icon.
- Electron apps keep config/logs/caches in `$XDG_CONFIG_HOME/<AppName>` (`~/.config/<AppName>`), not `~/.cache`.

### Vendor `.deb` on Void (no dpkg, no root)

```sh
mkdir -p /tmp/pkg && cd /tmp/pkg
ar x ~/Downloads/vendor.deb          # control.tar.xz, data.tar.xz, debian-binary
tar xf control.tar.xz && cat control # Package/Version/Depends
tar xf data.tar.xz
ldd ./opt/<vendor>/<binary> | grep -E 'not found|=>'
```

- `Depends:` overstates Debian coupling (versioned `libicu` ranges are a probe
  list); trust `ldd` plus a real run.
- Prefer per-user install (`~/.local/opt/<app>/` + launcher with absolute
  `Exec=`); reproduce only the `/etc/...` parts of `postinst` in user configs.
- Run GUI binaries with `DISPLAY=:0` before declaring them broken.
- Check `xbps-query -Rs <name>` before promising a package exists; ignore
  AI-generated how-to blogs promising `.deb`/Flatpak for apps that never shipped
  on Linux; verify via vendor page, AUR RPC, Flathub.

## PipeWire (and PulseAudio → PipeWire migration)

Packages: `pipewire wireplumber` (`pipewire-pulse` does NOT exist as a package —
it is `/usr/bin/pipewire-pulse` inside `pipewire`); `alsa-pipewire` is the ALSA
bridge.

PulseAudio respawns on XFCE via `/etc/xdg/autostart/pulseaudio.desktop` AND the
panel plugin, so killing it alone never works:

```sh
sudo mv /etc/xdg/autostart/pulseaudio.desktop /etc/xdg/autostart/pulseaudio.desktop.disabled
sudo sed -i 's/; autospawn = yes/autospawn = no/' /etc/pulse/client.conf
kill $(pgrep -x pulseaudio) 2>/dev/null; sleep 2
pgrep -x pulseaudio && echo RETURNED || echo DEAD
```

Start order (session): `pipewire` → `wireplumber` → `pipewire-pulse` with
`XDG_RUNTIME_DIR=/run/user/$(id -u)`. Verify `pactl info | grep 'Server Name'`
shows `PulseAudio (on PipeWire N)`.

### Persistence: one runit service (preferred)

`/etc/sv/pipewire/run` supervises all three sequentially:

- `chpst -u <user>:audio` — the `:audio` group must be explicit or `/dev/snd`
  access fails on a fresh boot.
- Wait for `/run/user/${uid}` to exist (no timeout).
- Inherit `DBUS_SESSION_BUS_ADDRESS` from the running `xfce4-session`
  environ with retry (rtkit/portals); audio works without it minus rtkit.
- `trap` TERM and kill all three on exit so runsv leaves no orphans holding the
  pulse socket.
- `exec 2>&1` so stderr reaches svlogd (`/var/log/pipewire/current`).
- Disable the XFCE autostart entries; the live session keeps respawning its own
  pulse until next login — either kill the intruder or reboot.

Legacy alternative (still valid on some hosts): copy
`/usr/share/applications/{pipewire,pipewire-pulse,wireplumber}.desktop` into
`/etc/xdg/autostart/`; add `sleep 2` to `Exec=` of wireplumber to fix the boot
race (i.e., alone `auto_null` sink = wireplumber dead).

### ALSA → PipeWire wiring on Void (important quirk)

`/etc/alsa/alsa.conf.d` is NOT scanned by Void's `alsa.conf`: the @hooks only load
`/var/lib/alsa/conf.d`, `/usr/etc/alsa/conf.d`, `/etc/alsa/conf.d`,
`/etc/asound.conf`, `~/.asoundrc`, `~/.config/alsa/asoundrc`. The `alsa-pipewire`
package installs its confs into `/usr/share/alsa/alsa.conf.d/` which is IGNORED —
ALSA apps fall through to raw hw and fail with
`Playback open error: -16, Device or resource busy`.

```sh
sudo mkdir -p /etc/alsa/conf.d
sudo ln -sf /usr/share/alsa/alsa.conf.d/50-pipewire.conf \
  /usr/share/alsa/alsa.conf.d/99-pipewire-default.conf /etc/alsa/conf.d/
# then retire a hand-written /etc/asound.conf if present
speaker-test -D default -t sine -l 1 -f 880
```

Symlinks (not copies) so package upgrades flow through.

### PipeWire pitfalls

- Monitor pipewire-pulse by CMDLINE (`pgrep -f 'pipewire .*pipewire-pulse.conf'`):
  `/usr/bin/pipewire-pulse` is a symlink, comm is `pipewire`.
- `Address already in use` → live pulse or stale
  `/run/user/1000/pulse/{native,pid}`; kill and remove, then retry.
- `pactl` "Connection refused" with pipewire/wireplumber alive → stale pulse
  sockets, same fix.
- Hotplugged USB audio does not appear until wireplumber restarts
  (`pkill -x wireplumber` then relaunch with XDG_RUNTIME_DIR). No `systemctl --user`.
- SIGKILL (`killall -9`) on PipeWire leaves USB audio in a broken state (sink
  RUNNING, no sound) — use SIGTERM; if already broken,
  `sudo modprobe -r snd_usb_audio && sudo modprobe snd_usb_audio` or replug.
- Headless/SSH: export `XDG_RUNTIME_DIR=/run/user/$(id -u)` before any pactl/pw
  command; without it `pw-cli` says "Host is down".
- JACK: runit service for `jackd` with a USB wait loop; device by name
  (`-d hw:<card>`), `-p 256 -n 3`; ALSA bridge vs PipeWire bridge.

## Desktop performance triage (quick)

- `ps` `%CPU` is per process — sum across renderers before reporting "1 core".
- Renderer count ≈ open tabs; find the heavy tab via `ss -tnp | grep pid=<PID>` +
  `getent hosts <IP>` (cmdline has no URL).
- One renderer pinned at ~100% with stable RSS = JS loop; kill that PID only.
- GPU acceleration: `/proc/<gpu-pid>/fd` holding `/dev/dri/renderD128`;
  check `swiftshader` in maps for software fallback. Chromium feature names
  change between versions and invalid flags are silently ignored — verify the
  string exists in the binary before promising VA-API.

## Never use another distro's tools

No `journalctl`, `systemctl`, `dpkg`, `apt`. Kernel log: `dmesg --time-format iso`;
services: `sv`; packages: `xbps-*`.
