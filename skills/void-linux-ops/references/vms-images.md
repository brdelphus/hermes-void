# VMs, Containers and Void Image Builds

## QEMU/KVM on Void hosts

```sh
groups | grep -o kvm            # user must be in kvm (or run as root)
```

Canonical invocation: `-enable-kvm -cpu host -m 2G`, OVMF for x86_64
(`OVMF_CODE.4m.fd`/`OVMF_VARS.fd`) or `-M virt -cpu cortex-a57` + QEMU EFI for
aarch64; serial to a file, `-display none`, `hostfwd=tcp::<port>-:22`.

- **USB passthrough needs `-device qemu-xhci` first** — q35 has no USB bus by
  default; without it `No 'usb-bus' bus found for device 'usb-host'`.
- Release the host driver before passing the device
  (`echo <busid> > /sys/bus/usb/drivers/<drv>/unbind`); this also drops the netdev.
- Kill VMs by PID (`pgrep -af qemu-system` → `kill <pid>`); `pkill -f <image
  path>` matches your own shell.
- `sudo` without a NOPASSWD grant prompts for a password — the unprivileged
  `unbind` alone is usually sufficient.

## VirtualBox on Void

- **Never run VirtualBox as root**; `~/VirtualBox VMs` for user VMs. Migrating
  root-owned VMs requires unregistering from `/root/.config/VirtualBox/VirtualBox.xml`,
  moving folders, re-registering as the user.
- After `xbps upgrade virtualbox-ose`, `rc=-1912
  VERR_VM_DRIVER_VERSION_MISMATCH` is usually the OLD module still loaded: check
  `/sys/module/vboxdrv/version` vs `VBoxManage --version`, then
  `rmmod vboxnetflt vboxnetadp vboxdrv; modprobe vboxdrv vboxnetadp vboxnetflt`
  (use `sudo bash -c`). See `kernel-boot.md`.
- GUI from an agent shell needs `DISPLAY=:0 XAUTHORITY=~/.Xauthority`.
- Boot menu invisible → EFI/display settings in the VM config; `--accelerate3d`
  rejected by controllers that do not support it.

## Void QCOW2 / OCI cloud image workflow

Build sequence for a reproducible Void cloud image:

1. Validate args, reserve a free NBD device, create QCOW2, `qemu-nbd --connect`.
2. GPT: 256M EFI vfat + rest ext4; `sleep 3`, `blockdev --rereadpt`, `partx -a`.
   (`partx -u` right after `--connect` fails with `failed to read partition table`.)
3. Mount, download/extract the Void ROOTFS tarball, bind `/proc /sys /dev /dev/pts`.
4. Configure xbps repo, upgrade COMPLETELY, install packages.
5. Build OpenRC from source if the image needs it; install cloud-init; optional
   cloud provider agent package if the target needs one.
6. Seed users, SSH keys, sysctl, runlevels. Seal. Build initramfs. Sync + unmount
   + disconnect NBD.

### Rootfs / xbps inside a chroot

- A stale `live/current` ROOTFS combined with current repos breaks transactions
  (`liblastlog2-x in transaction breaks installed pkg 'util-linux-2.40.x'`).
  First RUN on any Void rootfs:
  `xbps-install -Syu xbps && xbps-install -Syu && xbps-install -Sy <pkgs>`.
  The full `-Syu` (no args) is mandatory and is the slowest step (~200 packages).
- **Kaniko cannot build a Void rootfs image**: each RUN executes in the builder's
  userspace (Debian glibc) so `xbps-install` dies with
  `GLIBC_2.38 not found`. Use podman/buildah (native on an aarch64 node, or
  x86 cross with `qemu-user-static` + binfmt), never kaniko.
- `qemu-user-aarch64` from Void is dynamic and cannot serve as a binfmt
  interpreter for containers; extract a static one from
  `docker.io/multiarch/qemu-user-static` with rootless podman. Verify emulation
  before a long build:
  `QEMU_LD_PREFIX=<rootfs> LD_LIBRARY_PATH=/usr/lib:/usr/lib64 qemu-aarch64-static <rootfs>/usr/bin/xbps-install -V`
  → must print `XBPS: <ver>`; create `lib -> usr/lib` inside the extracted rootfs
  (`/lib` is a symlink on Void).
- Registering binfmt is root-only (global kernel facility); check which
  binaries have NOPASSWD first (`sudo -n -l`) so it can run non-interactively.
- Cross-builds under qemu-user are slow (20-40 min for pip/uv compiling
  `ruamel.yaml.clib`, `pynacl`): do not abort for slowness.

### Services in the image: sshd belongs to runit

```sh
mkdir -p "$ROOTFS/etc/runit/runsvdir/default"
ln -sf /etc/sv/sshd "$ROOTFS/etc/runit/runsvdir/default/sshd"
rm -f "$ROOTFS/etc/init.d/sshd"
```

An OpenRC init script that daemonizes loses the PID: `rc-status` says stopped while
sshd runs with ppid 1, nobody respawns it, and after an openssh upgrade the old
process serves with swapped libs (connections reset before the banner). General
rule: `rc-status` = stopped for a running process means a leaked daemon; if it is
the access path, it must be supervised. `/var/service/<svc>` on Void resolves to
`/etc/runit/runsvdir/default/<svc>` — one symlink is enough.

### Cloud-init / OCI SSH key placement

Three layers make SSH key injection reliable on cloud providers whose metadata
service is at `169.254.169.254`:

1. `dhcpcd -w` so DHCP completes before network-online (IMDS route exists).
2. `/etc/ssh/sshd_config.d/00-cloud.conf` with `PasswordAuthentication yes` as
   fallback.
3. cloud.cfg `bootcmd` fetching the key from IMDS
   (`http://169.254.169.254/.../metadata/ssh_authorized_keys` — path varies by
   provider) into the default user's `.ssh/authorized_keys` before the ssh module
   runs.

Never pre-bake keys, never use ansible. Most providers inject exactly one SSH
key per instance. If key auth fails, check the provider's serial/console log for
early boot output.

### Boot test (a build that does not boot is not a delivery)

- Run the build in background, detect completion by the `==> Done:` line in the
  log (the qcow2 grows during the build, so size/mtime prove nothing).
- Test a COPY of the image; add `cloud-init=disabled` to `grub.cfg` on the copy.
- Guest checklist: `uname -m/-r`, `/etc/runit/runsvdir/default/`, `sv status
  sshd`, `test -e /etc/init.d/sshd` (must be absent), `cloud-init status`,
  `ip -4 addr show eth0`, `curl -sfL https://get.k3s.io | sudo -n sh -` then
  `kubectl get nodes` + `.status.nodeInfo.containerRuntimeVersion`.
- Shut down with `poweroff` and kill qemu by PID.

## Container images with a Void rootfs

- The image must declare the Void rootfs as base and run xbps inside the build
  (podman/buildx + qemu, one `buildx` invocation per architecture).
- On aarch64 rootfs under qemu, a single `uv sync` can take 30+ min.
- `uv sync --frozen --no-dev --link-mode=copy --extra <backend>`: any backend not
  in the `all` profile must be embedded via `--extra` or it will try a lazy
  install at runtime in a pod with no PyPI access.
- Editable-only Python projects (installers that refuse wheel/sdist builds)
  must be installed with `uv sync` without `--no-editable`, and the source
  directory must stay in the image.
- `cp` alias `cp -i` can silently skip overwriting the Dockerfile — use `cp -f`
  and prove with `md5sum` before starting the build.

## Stale NBD recovery

Failed or locked builds leave kernel NBD state behind: check
`cat /sys/block/nbd*/pid`, disconnect with `qemu-nbd --disconnect`, reset
`/sys/block/nbdX/device/delete`, and reserve a free `/dev/nbdN` before starting.
