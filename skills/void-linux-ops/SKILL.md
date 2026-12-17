---
name: void-linux-ops
description: "Use when operating Void Linux: xbps, runit, upgrades."
version: 1.0.0
author: Valéria
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: [void-linux, xbps, xbps-src, runit, upgrades, system-maintenance, dkms, luks]
triggers:
  - "void linux"
  - "atualizar o void"
  - "upgrade void"
  - "xbps"
  - "xbps-src"
  - "void-packages"
  - "runit"
  - "sv status"
  - "vkpurge"
  - "install package on void"
---

# Void Linux Operations (umbrella)

## When to Use

Use for any task on a Void Linux host: installing/updating/removing packages with
xbps, building or bumping packages with xbps-src, creating or debugging runit
services, running a system upgrade, kernel/vkpurge/DKMS work, initramfs/GRUB and
LUKS boot unlock, storage repair, networking/SSH policy, desktop/audio setup, and
QEMU/VirtualBox or Void image builds. Also load it whenever a Void host is the
target of a bigger task (migration, image build, cluster node maintenance).

Single entry point for operating a Void Linux host: packages (xbps), source
packages (xbps-src templates), init (runit), upgrades, kernel/boot, storage,
network, desktop/audio, VMs and image builds.

## Ground rules

- **Void is not systemd and not Debian.** `systemctl`, `journalctl`, `dpkg`,
  `apt` do not exist — running them returns empty output and wastes the turn.
  Logs: `dmesg --time-format iso` (needs privileges for full ring),
  `/var/log/...`, socklog under `/var/log/socklog/`. Services: `sv`.
- **Never claim support/features from other distros.** Order: `xbps-query -Rs <pkg>`
  → handbook https://docs.voidlinux.org → `void-packages/srcpkgs/`. If the
  handbook says it is supported, it is. History shows Arch/Fedora/Debian
  experience does not carry over.
- **Present the plan before any destructive action** (upgrade, removal,
  migration). Count packages, flag kernel/reboot, flag broken-shlib removals.
  Wait for explicit confirmation.
- **Privilege pattern on non-interactive hosts**: check `sudo -n -l` first. When
  only a wrapper is granted NOPASSWD (commonly `/usr/bin/bash`), use
  `sudo -n /usr/bin/bash -c '...'`; when specific binaries are granted, use
  `sudo -n <cmd>`. `sudo -S` (password via stdin) is often blocked by tool guards
  — prefer a sudoers drop-in (`/etc/sudoers.d/`) or `SUDO_ASKPASS`.
- **Non-interactive shell quirks**: `noclobber` may be on (`>|` or `rm -f`
  first); `cp` may be aliased to `cp -i` (use `cp -f` and verify with checksums);
  `~` may resolve to an agent profile home (use absolute paths); a foreground
  `&` may be rejected (use `setsid -f` or the tool's background mode); long
  builds/upgrades should run detached with a log file.
- **Remote upgrades always detached** (`screen -dmS` or `setsid -f`), never in
  the foreground: the transaction replaces dhcpcd/wpa_supplicant/openssl and can
  kill the SSH session holding xbps. Check `command -v screen` first — it is not
  installed everywhere.
- **`/usr/src/void-packages` is an upstream mirror**: never `git commit`, never
  `git push` unless the user explicitly asks for an upstream PR.
- **Device names flip between boots.** Use UUID in `crypttab`, `fstab`, GRUB
  `root=`, and cryptsetup tokens. Resolve with `blkid`, never reuse `/dev/sdX`.

## Command matrix

| Task | Command |
|---|---|
| sync repo index | `sudo xbps-install -S` |
| pending updates (dry-run) | `sudo xbps-install -Sun` (always with `-S`) |
| full upgrade | `sudo bash -c 'xbps-install -Suvy'` (run twice) |
| clean cache + orphans | `sudo xbps-remove -Oo` (dry-run `-Oon`) |
| hold / unhold package | `sudo xbps-pkgdb -m hold \| unhold <pkg>` |
| search repos / installed | `xbps-query -Rs <pat>` / `xbps-query -l` / `xbps-query -s <pat>` |
| package info | `xbps-query -p pkgver <pkg>`, `-p rdeps <pkg>`, `-R -p filename-sha256 <pkg>` |
| old kernels | `sudo vkpurge list` → `sudo vkpurge rm all` |
| services | `sudo sv status \| up \| down \| restart <svc>` |
| DKMS modules | `sudo dkms status`; build log `/var/lib/dkms/<mod>/<ver>/build/make.log` |
| initramfs | `lsinitrd /boot/initramfs-<kver>.img`; rebuild `sudo dracut -f --kver=<kver>` |
| GRUB | `sudo grub-mkconfig -o /boot/grub/grub.cfg` (alias `update-grub`) |
| reboot needed? | `/var/run/reboot-required`, `xcheckrestart` (package `xtools`) |

## Which init? Prove it

```sh
cat /proc/1/comm            # "runit" or "openrc-init"
pgrep -x runsvdir && pgrep -x runsv | wc -l   # dozens of runsv children = runit
```

The presence of `/usr/bin/rc-service`, `rc-update`, `/etc/init.d/` or
`/run/openrc` proves nothing: Void ships a runit service named `openrc`
(`/etc/sv/openrc/run`) that runs `openrc sysinit/boot/default` and ends in
`exec sleep infinity` just to populate those paths for compatibility. Judging by
binary presence diagnoses the wrong supervisor.

## Upgrade in one breath

```sh
sudo xbps-install -S                      # refresh repodata FIRST
xbps-install -Sun | wc -l                 # honest pending count
sudo bash -c 'xbps-install -Suvy'         # twice — xbps upgrades itself
sudo xbps-remove -Oon                     # preview
sudo xbps-remove -Oo                      # cache + orphans
sudo vkpurge list && sudo vkpurge rm all  # old kernels (read the list first)
```

Full routine, ordering and pitfalls: `references/system-upgrade.md`.

## References

- `references/xbps.md` — package management: cache/orphan semantics, broken
  shlib, RSA signature failures, hold/unhold, local repos, xbps-rindex,
  cross-machine transfer, mirrors.
- `references/system-upgrade.md` — full upgrade routine (pre-flight, order,
  void-packages check, kernel/vkpurge, reboot verification, pitfalls).
- `references/xbps-src.md` — template anatomy, bumping an existing package,
  local build/install, masterdir recovery, repo layout, upstream PR conventions.
- `references/runit-init.md` — creating/operating services, logging, chroot vs
  live activation, openrc core-service trap, RLIMIT_NOFILE, /dev/pts, sudoers.
- `references/kernel-boot.md` — vkpurge, DKMS failures, dracut/initramfs,
  GRUB, `rd.break` shell, pstore/ramoops, LUKS unlock tokens.
- `references/storage.md` — LUKS home relocation, crypttab/fstab, keyfile
  backup, XFS EUCLEAN repair, stale NBD.
- `references/network.md` — iwd + dhcpcd, hostapd AP, driver conflicts,
  SSH auth policy, sudoers sort order.
- `references/desktop-audio.md` — desktop install from source, vendor .deb and
  AppImage, PipeWire/PulseAudio migration, ALSA conf layout on Void.
- `references/vms-images.md` — QEMU/KVM, VirtualBox, Void QCOW2/OCI image
  builds, container images from a Void rootfs.
