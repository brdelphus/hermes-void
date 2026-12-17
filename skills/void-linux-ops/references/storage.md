# Storage on Void — LUKS, crypttab/fstab, XFS

## Encrypted home relocation

Target pattern on Void servers: encrypted volume (LUKS) mounted at `/mnt/data`,
home moved there and exposed via symlink (`/home/<user>` → `/mnt/data/home-<user>`).

Pre-flight:

```sh
findmnt /home                       # no fstab entry = it lives inside /
df -h /mnt/data                     # must exceed home size
fuser -mv /home/<user> 2>/dev/null  # who holds the home open
```

Order that works:

1. Stop every service writing to the home (`sv down ...`), verify with `fuser`.
2. Copy detached and verify BEFORE swapping: `rsync -aHAX` then compare counts and
   `du` of the resolved paths (`du -sh` on a symlink reports 0 afterwards).
3. Swap: rename the old dir, create the symlink
   (`mv /home/<user> /home/<user>.old && ln -s /mnt/data/home-<user> /home/<user>`).
4. Bring services back; validate boot ordering (services must wait for the LUKS
   mount: `while ! mountpoint -q /mnt/data; do sleep 5; done`).
5. Reboot, log in fresh, delete the old tree.

Pitfalls:

- `find /home/<user> -type f` returns 0 once it is a symlink — use `find -L`.
- `rm -rf <dir>` does not follow symlinks (links removed, targets survive).
- Credential vaults kept outside the home (`.aws`, `.oci`, `.ssh`,
  `gitconfig`) lose their purpose once the home itself is on the same LUKS volume —
  consolidate by `stat -c '%d'` on both paths.
- Before blaming the move for a broken service, check logs with timestamps from
  before the work.

## crypttab + fstab

```
# /etc/crypttab
luks-data UUID=<luks-device-uuid> none luks   # `none` + token-based unlock

# /etc/fstab
UUID=<mapper-fs-uuid> /mnt/data xfs defaults 0 2
```

Everything by UUID: `crypttab`, `fstab`, GRUB `root=`, cryptsetup token. Device
letters flip between boots (same volume appeared as `/dev/sdb3` then `/dev/sda3`).
Check tokens with `sudo cryptsetup token export --token-id 0 /dev/sdX` and
`sudo blkid -t TYPE=crypto_LUKS -o device`.

Do not trust `dmesg | grep -i crypt` to prove unlock — use `lsblk`/`findmnt`.

## XFS EUCLEAN (`Structure needs cleaning`)

Symptoms: EUCLEAN/errno 117 on `rm`/`mkdir`/`mv` under a path, kernel log
`XFS ... Metadata corruption detected ... inode 0x... dinode` + `Unmount and run
xfs_repair`, and **xbps aborting the whole transaction** on one package
(`[unpack] failed to extract files: Structure needs cleaning`).

Dead ends (do not waste a reboot): `fsck=1` in fstab (Void dracut `fsck_able()`
has the xfs case commented out and returns 1), `ro` on cmdline blocks the guard,
`fsck.xfs` refuses on interactive/tty, `xfs_repair` cannot run on a mounted fs
(not even read-only), `xfs_scrub` needs kernel online scrub, `xfs_db -x` corrupts
more.

Working procedure — `xfs_repair` already ships inside the initramfs:

1. Boot with `rd.break=pre-mount` (edit `/etc/default/grub`, `update-grub`).
2. At `dracut:/#`:
   ```sh
   blkid                       # resolve by UUID, never by sdX name
   xfs_repair -v /dev/XXX      # never -L unless the log is unrecoverable
   # dirty log: mount + umount the fs first, then repair
   ```
3. `exit` to continue booting.
4. **Remove `rd.break=pre-mount` and `update-grub` immediately.**
5. Verify: `touch`/`rm` in the affected dir succeeds, `dmesg | grep -ic 'metadata
   corruption'` is 0, then re-run `xbps-install -Suy`.

Blast radius is metadata only; a separate data volume is unaffected. Check
`smartctl` and I/O speed before assuming the disk is dying.

## qcow2 image hygiene after NBD disconnect

`JBD2: I/O error when updating journal superblock` / `EXT4-fs error ... Couldn't
clean up the journal` after disconnecting nbd with the fs mounted r/w is residue,
not proof of corruption. Verify read-only:

```sh
qemu-nbd --read-only --connect=/dev/nbd7 imagem.qcow2; sleep 3
blkid -s UUID -o value /dev/nbd7p2; e2fsck -fn /dev/nbd7p2
qemu-nbd --disconnect /dev/nbd7
```

`I/O error, dev nbdX, sector 0` right after `NBD_DISCONNECT` is expected noise;
only `e2fsck -fn` rc≠0 means damage.
