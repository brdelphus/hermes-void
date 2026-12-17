# xbps — Package Management on Void Linux

## Core commands

```sh
sudo xbps-install -S                 # sync repository index (repodata)
xbps-install -Sun                    # dry-run: list pending updates
sudo xbps-install -Suvy              # sync + update, verbose, assume yes
sudo xbps-install -S <pkg> [<pkg>]   # install (always -S to refresh first)
sudo xbps-install -Suf <pkg>         # force reinstall
sudo xbps-remove -R <pkg>            # remove package + orphans? (-R = recursive)
sudo xbps-remove -Oo                 # clean obsolete cache + orphan packages
sudo xbps-pkgdb -m hold <pkg>        # pin a package (block upgrades)
sudo xbps-pkgdb -m unhold <pkg>      # release it
```

Querying:

```sh
xbps-query -l                       # installed packages (lines start with ii)
xbps-query -s <pattern>             # search installed only
xbps-query -Rs <pattern>            # search repositories
xbps-query -p pkgver <pkg>          # installed version
xbps-query -p rdeps <pkg>           # reverse dependencies
xbps-query -p mtime <pkg>           # install timestamp
xbps-query -R -p filename-sha256 <pkg>   # expected sha256 from repodata
xbps-query -L <pkg>                 # files owned by an installed package
xbps-query -o <file>                # which package owns a file
```

`xbps-install -Su` needs `-y` (or `echo y |`) in non-interactive shells: they
cannot answer `[Y/n]` prompts.

## Dry-run trap: `-n` reads the LOCAL index

`xbps-install -Sun` only compares against the repodata already on disk. Without
`-S` a stale index answers "nothing pending" with total confidence (real case:
first query 0 pending, 34 after `-S`: kernel, openssl, openssh, ca-certificates).
Always `sudo xbps-install -S` first — on remote hosts
too. With `-S` included, an empty `-Sun` is a real verdict.

## Cache and orphans — `-O`, `-OO`, `-o` are different things

- `-O` / `--clean-cache`: removes **outdated** `.xbps` from the cachedir.
- `-OO`: also removes archives of **uninstalled** packages. It deliberately
  KEEPS the `.xbps` of installed versions (fast reinstall without download).
- `-o` / `--remove-orphans`: removes orphan packages (unused dependencies).

So `/var/cache/xbps` "always grows back": it mirrors installed packages. On a
~2200-package host it reaches ~7 GB. To empty it completely:
`sudo rm -rf /var/cache/xbps/*`. Preview with `sudo xbps-remove -Oon`.

## Broken shlib blocks the whole update

Symptom: `broken, unresolvable shlib 'libQt_6_PRIVATE_API.6.10.2'` — a package
was built against a private API the system no longer has (common on Qt6 minor
bumps). The deadlock is broken by removing the culprit, updating libs, then
reinstalling:

```sh
echo y | sudo xbps-remove -yf telegram-desktop
echo y | sudo xbps-install -ySu          # pulls the new Qt
echo y | sudo xbps-install -y telegram-desktop
```

## Signature failure aborts the WHOLE transaction

Symptom: `ERROR: <pkg>: the RSA signature is not valid!` +
`ERROR: <pkg>: removed pkg archive and its signature.` + `Transaction failed!`
and nothing is updated (xbps rolls back). Triage in this order:

1. Compare sha256: `curl` the package and check it against
   `xbps-query --repository=<url> -R -p filename-sha256 <pkg>`. If it matches,
   the package is fine — the bad `.sig2` is upstream, not the local machine.
2. Download the same package from a second mirror; the `.xbps` must be
   byte-identical (`.sig2` differing between mirrors is normal).
3. Control: install another recent package that is NOT cached (a `0 downloaded`
   log line means it came from cache and is not a valid test).

Workaround to unblock the rest:

```sh
sudo xbps-pkgdb -m hold <pkg>
sudo xbps-install -Suvy
sudo xbps-pkgdb -m unhold <pkg>   # after upstream fixes it
```

## TLS errors during fetch

`Certificate verification failed` / `Operation not permitted` on fetch is the
internal fetch TLS, not `ca-certificates` (`openssl s_client` and `curl` can both
be fine). xbps uses its cache automatically: if the `.xbps` + `.sig2` are already
in `/var/cache/xbps/`, the upgrade completes with `0 downloaded`. Check with
`ls /var/cache/xbps/ | grep <pkg>`.

## Local repository install

```sh
mkdir -p ~/repodir && cp -f <pkg>.xbps ~/repodir/
cd ~/repodir && rm -f x86_64-repodata
xbps-rindex -f -a *.xbps
sudo -n xbps-install -y -f -R ~/repodir <pkgname>
```

- `xbps-rindex -a` does NOT refresh an existing entry with the same pkgver —
  remove the repodata file first or installs fail with
  `checksum does not match repository index`.
- `xbps-src` (current layout) writes binaries to a per-branch SUBDIR, e.g.
  `hostdir/binpkgs/<branch>/`. The root `hostdir/binpkgs` has no index, so
  `-R` pointing there silently installs nothing. Locate with
  `find hostdir/binpkgs -name '<pkg>*.xbps'`.
- Nonfree/restricted builds land in `hostdir/binpkgs/nonfree/` — pass both
  `--repository` paths or the one that actually contains the package.
- Custom local repos may point at a subdir such as `hostdir/binpkgs/obs-update/`.

## Host with rdepends integrity check

`xbps-pkgdb -a` verifies the installed pkgdb and reports files that changed
since install; useful after manual file surgery in `/usr`.

## Mirrors

The default mirror (repo-fastly.voidlinux.org) can crawl (~30-130 KB/s) on big
packages. If ETA > 5 min, use `-R <mirror>` or edit `/usr/share/xbps.d/`.
Mirror list: https://docs.voidlinux.org/xbps/repositories/mirrors/index.html

## Version verification helper

```sh
xbps-query -l | wc -l                       # total packages
xbps-query -l | grep linux                  # installed kernels
xbps-query -l | grep '^ii' | awk '{print $3}'
```

## Non-managed software

Tarball servers (Jellyfin, Syncthing, MinIO) are not tracked by xbps — update
them manually. VUP packages (`vuru`) update separately:
`sudo vuru install -Sy <pkgs>`; install vuru with
`sudo xbps-install -R https://github.com/VUP-Linux/vup/releases/download/core-x86_64-current -Sy vuru`.
