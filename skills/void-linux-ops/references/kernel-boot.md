# Kernel, Boot, Initramfs and DKMS on Void

## Kernel packages and removal

```sh
uname -r
xbps-query -l | grep linux
sudo vkpurge list          # gate — read it
sudo vkpurge rm all        # everything except running + pkg-owned kernels
```

Kernel package names look like `linux7.2-7.2.11_1`; installing does not activate
until reboot. `vkpurge` calls its `50-grub` hook and regenerates
`/boot/grub/grub.cfg`; verify `GRUB_DEFAULT=0` resolves to the new kernel with
an old one as fallback. Stale directories in `/lib/modules/` not owned by xbps
packages are orphans — remove explicitly.

## DKMS

DKMS builds every registered module on every kernel post-install hook
(`/etc/kernel.d/post-install/10-dkms`). Logs live in
`/var/lib/dkms/<mod>/<ver>/build/make.log`, NOT `/var/log/`.

```sh
ls /lib/modules/
dkms status
lsmod | grep -iE '<chip>'
readlink -f /sys/class/net/<iface>/device/driver
```

- `dkms status` distinguishes `added` (registered, never built) from `installed`.
- **FAILED in the upgrade log is often a historical orphan** (module for kernel
  5.4.x that no longer exists). Validate only the new kernel line.
- **The failing module is only a problem if the hardware uses it.** Real case:
  `88x2bu-20230424` fails on 6.18 but the AP runs on in-kernel `rtw88_8822bu`
  (`readlink /sys/class/net/<if>/device/driver` proves it). Then remove the DKMS
  package instead of repairing it.
- **Two DKMS packages may install the same `.ko`** (`88x2bu.ko`) — check ownership
  with `xbps-query -l | grep -i <mod>`. Loading both crashes the machine.
- Common breakages on 6.18: `EXTRA_CFLAGS`/`-I$(src)` no longer propagated
  (use `ccflags-y`, `-I$(M)`), removed `from_timer`/`del_timer_sync`, missing
  `-DCONFIG_LITTLE_ENDIAN`. Prefer a maintained fork over patching the Void
  template.
- **Module on disk is not module in memory.** After `xbps upgrade virtualbox-ose`
  the userspace reports `rc=-1912 VERR_VM_DRIVER_VERSION_MISMATCH` while the new
  `.ko` is already installed. Fix without rebuild (no VM running):
  ```sh
  cat /sys/module/vboxdrv/version; VBoxManage --version
  sudo bash -c 'rmmod vboxnetflt vboxnetadp vboxdrv; modprobe vboxdrv; modprobe vboxnetadp; modprobe vboxnetflt'
  ```

## initramfs (dracut)

Void uses dracut. Kernel post-install regenerates the image; verify with
timestamps (`stat -c '%y %n' /boot/vmlinuz-* /boot/initramfs-*.img`).

```sh
lsinitrd /boot/initramfs-<kver>.img | grep -iE 'cryptsetup|dm-crypt|crypttab|id_ed25519|virtio_(blk|net)'
sudo dracut -f --kver=<kver>
```

- **Never `lsinitramfs`** — that is initramfs-tools (Debian), absent here and it
  fails silently behind `2>/dev/null`, making you think files are missing.
- **Cross-version dracut trap**: installing a kernel while another is running
  makes dracut resolve modules from the RUNNING kernel's `modules.dep`; a driver
  that became modular (e.g. `virtio_net`) is left out of the new initramfs. Fix
  with `/etc/dracut.conf.d/10-virtio-cloud.conf`:
  `add_drivers+=" virtio_pci virtio_blk virtio_scsi virtio_net virtio_ring "`
- dracut module directories keep numeric prefixes on disk (`98dropbear`) but are
  referenced WITHOUT them (`add_dracutmodules+=" dropbear "`).
- `network-manager`'s `check()` returns 255, so it cannot be in `depends()` — add
  it via `add_dracutmodules` in `/etc/dracut.conf.d/`.

## GRUB and kernel cmdline

```sh
# /etc/default/grub → GRUB_CMDLINE_LINUX_DEFAULT="..."
sudo grub-mkconfig -o /boot/grub/grub.cfg     # or update-grub
cat /proc/cmdline                              # live parameters
```

GRUB boots with `ro` by default; many dracut guards (fsck, root mount) test for
it. `terminal_output gfxterm` can leave a machine with no visible menu — edit
`/etc/default/grub` in advance instead of relying on pressing `e` at boot.

## Getting a shell in the initramfs

`rd.shell` is NOT a breakpoint (it only drops to a shell if root mount fails).
Use `rd.break=<point>` where the points are
`cmdline|pre-udev|pre-trigger|initqueue|pre-mount|mount|pre-pivot|cleanup`.

```sh
sed -i 's|^GRUB_CMDLINE_LINUX_DEFAULT="\(.*\)"$|GRUB_CMDLINE_LINUX_DEFAULT="\1 rd.break=pre-mount"|' /etc/default/grub
update-grub
# ... repair at dracut:/# ...
sed -i 's| rd\.break=pre-mount||' /etc/default/grub && update-grub   # MANDATORY cleanup
```

Leaving `rd.break` behind makes every boot stop at the initramfs shell.

## Crash log persistence (pstore/ramoops)

Requires `CONFIG_PSTORE=y`, `CONFIG_PSTORE_RAM=m` (`zcat /proc/config.gz | grep -E 'PSTORE|RAMOOPS'`).

```sh
# cmdline: ramoops.mem_size=0x200000 ramoops.record_size=0x10000 ramoops.dump_oops=1
echo ramoops > /etc/modules-load.d/ramoops.conf
# /etc/modprobe.d/ramoops.conf: options ramoops mem_size=0x200000 record_size=0x10000 dump_oops=1
# /etc/sv/pstore-mount/run:
# #!/bin/sh
# if ! mountpoint -q /sys/fs/pstore; then mount -t pstore pstore /sys/fs/pstore; fi
# exec chpst -b pstore-mount pause
ln -sf /etc/sv/pstore-mount /var/service/pstore-mount
```

Read after crash: `ls /sys/fs/pstore/; cat /sys/fs/pstore/dmesg-ramoops-*`. Only
panics/oops captured (`kernel.panic=10`, `panic_on_oops=1`); softlockup/hung task
need `softlockup_panic`/`hung_task_panic`; power loss never persists.

## LUKS unlock at boot (dracut)

Two approaches:

1. **dropbear in initramfs** (manual password over SSH on port 2222): module
   `98dropbear` with `module-setup.sh` (`inst /usr/sbin/dropbear`, authorized_keys,
   host key, `inst_hook initqueue 99 dropbear-start.sh`), config
   `add_dracutmodules+=" network-manager dropbear crypt "`, crypttab entry with
   password `none`.
2. **cryptsetup-ssh token** (fully automated, no inbound SSH):
   ```sh
   xbps-install -y cryptsetup-ssh
   cryptsetup-ssh add --ssh-server=<ip> --ssh-user=<user> \
     --ssh-keypath=/root/.ssh/id_ed25519 --ssh-path=/home/<user>/keyfile /dev/sdX
   cryptsetup luksDump /dev/sdX | grep -A 10 'Tokens:'
   cryptsetup open --token-only /dev/sdX luks-data-test
   ```
   crypttab: `<name> UUID=<luks-uuid> none luks` (auto-detects the token; no
   `noearly`). Key must have no passphrase and the remote file must be readable by
   the SSH user (644). The remote keyfile is a single point of failure — keep a
   second copy on another host and compare sha256 without printing the content.

After any change: `sudo dracut -f --kver=<kver>`, then prove every bootable kernel
carries the key/token:

```sh
for v in $(ls /boot/vmlinuz-* | sed 's#.*vmlinuz-##;s#_1##'); do
  echo "$v: $(lsinitrd /boot/initramfs-${v}_1.img 2>/dev/null | grep -c id_ed25519)"
done   # expect 2 (private+public key) on ALL kernels
```

Prove the keyfile opens the volume (no pipeline):

```sh
sudo cryptsetup luksOpen --test-passphrase --key-file <keyfile> UUID=<uuid>; echo $?
```

## Hardware notes

- No `journalctl`: kernel messages via `dmesg --time-format iso`; `last -x | head`
  distinguishes crash from clean shutdown.
- `dmidecode` is usually absent; inventory from `/sys/class/dmi/id/*` and
  `/sys/firmware/dmi/tables/DMI` (binary, type 17 records for RAM slots; transfer
  base64 over SSH because `cat` over binary corrupts it). `free -h` rounds and
  hides reserved memory — use `MemTotal` from `/proc/meminfo`.
- Sensors: `sensors` (coretemp `high`/`crit` are per machine); fan RPM only with
  Super I/O driver bound. Kernel already enforces throttling at `crit`; `thermald`
  and `power-profiles-daemon` act earlier.
