# Void Linux System Upgrade Routine

Full routine: official repository, kernel, locally built void-packages, restricted
packages and VUP user packages.

## Step 0 — Present the plan first (mandatory)

Never start upgrading straight away. Before any `xbps-install`, summarize:

- how many packages will be updated
- whether a new kernel arrives (reboot needed)
- whether a package must be temporarily removed for a broken shlib
- whether `/usr/src/void-packages` exists and needs a pull/rebuild
- whether there are local builds / VUP / nonfree packages

Then ask for explicit confirmation. This step is not optional.

## Step 1 — Update void-packages (if it exists)

Local template edits (custom flags, Intel shlibs) conflict with `common/shlibs`,
so stash first:

```sh
cd /usr/src/void-packages
git stash
git pull
git stash pop
```

## Step 2 — Which templates changed vs what is built locally

```sh
cd /usr/src/void-packages
git diff --stat HEAD@{1}..HEAD 2>/dev/null | grep '^ srcpkgs/' \
  | sed 's|srcpkgs/||;s|/template.*||' | sort -u
ls hostdir/binpkgs/ | sed 's/-[0-9].*$//' | sort -u
```

No overlap → no rebuild needed; go straight to cleanup. Overlap → rebuild after
the system upgrade (Step 8).

## Step 3 — Upgrade official packages

```sh
sudo bash -c 'xbps-install -Suvy'
```

- Sync BEFORE auditing: `sudo xbps-install -S`, then `xbps-install -Sun | wc -l`.
- `sshd` restarting itself during the upgrade is expected (the openssh post-install
  restarts the service). The running SSH session often survives, but do not count
  on it — run detached.

## Step 4 — Run it again (xbps upgrades itself)

```sh
sudo bash -c 'xbps-install -Suvy'
```

## Step 5 — Cache and orphans

```sh
sudo xbps-remove -Oon     # preview
sudo xbps-remove -Oo
```

See `xbps.md` for `-O`/`-OO`/`-o` semantics.

## Step 6 — Remove old kernels

```sh
uname -r
sudo vkpurge list         # gate: read this before rm all
sudo vkpurge rm all
```

`vkpurge list` already excludes the running kernel and kernels owned by an
installed package, so it is normally safe before reboot. If an unexpected kernel
appears in the list (hand-placed in `/boot` or `/usr/lib/modules`), remove
explicit kernel names instead of `all`.

`vkpurge` regenerates GRUB through its `50-grub` hook — verify afterwards that
`GRUB_DEFAULT=0` points at the new kernel and a fallback remains:

```sh
grep -E '^GRUB_DEFAULT' /etc/default/grub
sudo grep -E '^\s*menuentry' /boot/grub/grub.cfg | head -6
```

### Step 6b — Orphan kernel directories

```sh
ls /lib/modules/ | sort
xbps-query -l | grep linux | grep '^ii' | awk '{print $3}'
```

Directories that match no managed kernel are orphans (real machines accumulate
many stale dirs across years of upgrades). Remove explicitly:
`sudo bash -c 'for k in <k1> <k2>; do rm -rf /lib/modules/$k; done'`.

## Step 7 — Reboot needed?

```sh
[ -f /var/run/reboot-required ] && echo 'REBOOT REQUIRED'
xcheckrestart 2>/dev/null || echo 'xtools not installed'
```

`xcheckrestart` (package `xtools`) lists processes holding deleted binaries.

## Step 8 — Bump / rebuild a void-packages template

See `xbps-src.md`. Investigate template history first; never commit upstream.

## Step 9 — Install rebuilt packages

```sh
find /usr/src/void-packages -name '<pkg>-<ver>*.xbps'
sudo xbps-install --repository=/usr/src/void-packages/hostdir/binpkgs \
  --repository=/usr/src/void-packages/hostdir/binpkgs/nonfree -yf <pkgs>
```

Cross-machine install: copy the `.xbps`, build a tiny local repo with
`xbps-rindex -f -a`, then `sudo xbps-install -y -f -R <dir> <pkg>`.

## Step 10 — VUP user packages

```sh
sudo vuru install -Sy visual-studio-code librewolf helium
```

## Post-upgrade verification

```sh
xbps-query -l | wc -l
uname -r
xbps-query -l | grep linux
echo "Running: $(uname -r) — Installed: $(ls -t /boot/vmlinuz* | head -1 | sed 's/.*vmlinuz-//')"
ls -lh /boot/initramfs-$(uname -r)*.img
stat -c '%y %n' /boot/vmlinuz-*
```

initramfs timestamp newer than vmlinuz = kernel post-install ran dracut.

## Pitfalls

- **Remote upgrade must be detached.** The transaction replaces dhcpcd,
  wpa_supplicant, libssl and libcrypto and can drop the SSH session; xbps dies on
  SIGHUP mid-transaction and leaves half-installed libs (`sshd` accepts TCP then
  resets before the banner: `kex_exchange_identification: read: Connection reset
  by peer`). Use `screen -dmS` if available, else:
  ```sh
  sudo setsid -f sh -c 'xbps-install -Suvy > /var/tmp/up.log 2>&1; echo "EXIT=$?" >> /var/tmp/up.log'
  ```
  Confirm `pgrep -f xbps-install`. Recovery if already broken: at the console,
  `sudo xbps-install -Suy && sudo sv restart sshd`.
- **`screen` may be missing** (`sudo screen -dmS` prints command not found, exit 0,
  empty log, upgrade never starts). Check `command -v screen` first.
- **XFS `Structure needs cleaning` (EUCLEAN) aborts the whole transaction.**
  One corrupt inode makes `[unpack]` fail and xbps rolls everything back. See
  `storage.md`.
- **DKMS `FAILED!` lines in the log are usually historical orphans.** The
  `/etc/kernel.d/post-install/10-dkms` hook tries every module in `/var/lib/dkms/*`
  for every kernel, so modules for kernels that no longer exist always fail.
  Validate only `dkms status | grep <new-kernel>` → `installed`.
- **Kernel upgrade on a LUKS host: prove the new initramfs unlocks.**
  ```sh
  lsinitrd /boot/initramfs-<new>.img | grep -iE 'volume.key|crypttab|cryptsetup|dm-crypt|id_ed25519'
  sudo cryptsetup luksOpen --test-passphrase --key-file <keyfile> UUID=<uuid>; echo $?
  ```
  (no pipe — `$?` of a pipeline is the last command). Without the keyfile/crypttab
  in the initramfs the new kernel asks for a passphrase and boot stalls, and with
  the volume in `fstab` without `nofail` the boot stops.
- **Broken shlib on Qt6 private APIs** — see `xbps.md`.
- **RSA signature failure** — see `xbps.md`.
- **Update routine must be idempotent**: run `xbps-install -Suvy` twice; the
  second pass installs the new xbps with the new xbps.
- **`/var/cache/xbps` refills by design** — mirror of installed packages.
