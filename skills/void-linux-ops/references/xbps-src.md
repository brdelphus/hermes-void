# xbps-src — Building Packages on Void Linux

Source tree: `/usr/src/void-packages` (mirror of
`github.com/void-linux/void-packages`). Templates live in `srcpkgs/<pkg>/template`.

## Non-negotiable rules

- **Never `git commit` / `git push` in `/usr/src/void-packages`.** Local bumps stay
  uncommitted (stash/reapply). Accident happened once and had to be reverted with
  `git reset HEAD~1 && git checkout -- srcpkgs/<pkg>/template`.
- **Investigate before flipping any flag or dependency:**
  ```sh
  cd /usr/src/void-packages
  git log --all --oneline -- srcpkgs/<pkg>/template
  git log -p --all -S "FLAG_NAME" -- srcpkgs/<pkg>/template
  ```
  Real case: OBS `-DENABLE_RNNOISE=OFF` was disabled with a reason (GCC 14
  warnings, dropped `rnnoise-devel`); re-enabling required knowing the history.
- **Confirm the requirement before building.** "Compile OBS with denoise" means
  audio (RNNoise) or video (hqdn3d — removed upstream). Wrong guess = 30 min lost.
- **Never run two `./xbps-src pkg` concurrently** on the same tree: the second
  wipes the first's autodeps from the shared masterdir and the first dies with a
  wall of `ld: cannot find /usr/lib/lib*.so`. Serialize; rerun the failed one.
- Restricted packages need `XBPS_ALLOW_RESTRICTED=yes` in `etc/conf`.

## Template anatomy

```sh
pkgname=foo
version=1.2.3
revision=1                 # reset to 1 on version bump; bump by 1 on flag change
build_style=cmake          # or generic / gnu-makefile / meson / qmake...
hostmakedepends="ninja pkg-config"   # build tools (do NOT list cmake with build_style=cmake)
makedepends="libfoo-devel"          # compile-time libs
short_desc="One-liner"
maintainer="Name <email>"
license="SPDX"
homepage="https://..."
distfiles="https://.../v${version}.tar.gz"
checksum=<sha256>
```

### Learned conventions

- **Do not list `cmake` in `hostmakedepends` when `build_style=cmake`** — the style
  pulls it automatically (upstream review feedback).
- **Do not list `depends=` for libraries the binary links against** — xbps-src
  detects them via shlibs and computes the right minimum version; explicit
  `depends=` overrides that. Applies to plugins/addons too.
- **`build_style=generic`** when you provide `do_build()`/`do_install()`; use
  `${CC} ${CFLAGS}` / `${CC} ${LDFLAGS}`, never bare `gcc`, or cross-arch CI
  (aarch64) fails on host headers.
- **`archs="noarch"` is invalid** — headers-only packages omit `archs`.
- Check the repo before writing a template: `xbps-query -Rs <name>` (e.g.
  nlohmann-json is packaged as `json-c++`; a duplicate fails with `file ... already
  installed by package`).
- Subpackage `foo-devel_package()` requires `ln -s foo foo-devel` in `srcpkgs/`.
- `.deb` distfiles extract transparently via `vsrcextract`.
- Missing header at build: find the right `-devel` package with `xbps-query -Rs`.

### Multi-distfile / submodule templates

```sh
distfiles="https://.../main-${version}.tar.gz
 https://.../extra.tar.gz>extra.tar.gz"
checksum="<main-sha256>
 <extra-sha256>"        # quoting is mandatory for multiline
skip_extraction="extra.tar.gz"
```

- `skip_extraction` names the RENAMED alias, otherwise everything extracts into
  the wrksrc and the top-level dir is not renamed to `$wrksrc`.
- Place extras in `post_extract()` with
  `vsrcextract --strip-components=1 -C <dest> extra.tar.gz`.
- `mv dir existing_dir` nests; `rm -rf` the placeholder first.
- `wrksrc=` is rejected by the linter (deprecated) — rename the tarball via the
  distfile alias (`...>foo-${version}.tar.gz`) so xbps-src derives it.
- `configure_args` paths are expanded on the HOST but run inside the chroot
  source dir (`/builddir/<pkg>-<version>/`) — hardcode the chroot path or pass in
  `do_configure()`.

## Bump an existing package

```sh
cd /usr/src/void-packages
git log --all --oneline -- srcpkgs/<pkg>/template   # 0. history first
git stash && git pull && git stash pop              # 1. clean tree
# 2. edit version= and revision=1
ls srcpkgs/<pkg>/patches/                           # 3. do patches still apply?
./xbps-src fetch <pkg>                              # 4. downloads source + shows checksum
# 5. put the new sha256 in checksum=
./xbps-src pkg <pkg>                                # 6. build
```

Check sibling dependency versions (`tg_owt`, Qt6 private API patches) before
building.

## Build and install locally

```sh
cd /usr/src/void-packages && ./xbps-src pkg <pkg>
PKG=$(find hostdir/binpkgs -name '<pkg>*.xbps' | head -1)   # per-branch subdir!
mkdir -p ~/repodir && cp -f "$PKG" ~/repodir/
cd ~/repodir && rm -f x86_64-repodata && xbps-rindex -f -a *.xbps
sudo -n xbps-install -y -f -R ~/repodir <pkgname>
```

## Masterdir recovery

- pkgdb says 0 packages but the dir holds 2.7 GB → corrupt pkgdb. Fix:
  ```sh
  rm -rf masterdir-x86_64 && ./xbps-src binary-bootstrap
  ```
  Use `binary-bootstrap` (prebuilt base). Plain `bootstrap` demands host `gnat` +
  `bsdtar`, absent on stock Void.
- Stale local repo after deleting `.xbps`: `rm -rf hostdir/binpkgs && mkdir -p
  hostdir/binpkgs` so repodata regenerates (symptom: `failed to install target
  dependencies (error 17)`).

## Reproducible backup after a successful custom build

```sh
BKP=~/<project>-void-build-backup
mkdir -p "$BKP"/{templates,sources,binpkgs,docs}
cp srcpkgs/<pkg>/template "$BKP/templates/"
cp hostdir/sources/<critical-dists>* "$BKP/sources/"
cp hostdir/binpkgs/<pkg>-*.xbps "$BKP/"
cd /usr/src/void-packages && git diff > "$BKP/docs/void-packages.patch"
tar czf ~/<project>-void-build-backup.tgz "$BKP"
```

Restore: `sudo xbps-install -y -f -R <bkp>/binpkgs <pkg>`.

## Upstream PR (only on explicit request)

- Fork `<your-gh-user>/void-packages`, branch from current `origin/master`, one commit
  per package. Commit formats per CONTRIBUTING.md:
  `New package: <pkg>-<ver>`, `<pkg>: update to <ver>.`, `<pkg>: <reason>`.
- Minimal scope: PR carries only the upstream-worthy delta (no personal flags).
- Squash safely: recreate the branch on current master rather than
  `git reset --soft <stale-master>` — a stale master reference makes the commit
  swallow the entire master diff (a real case: 299 files / +39k lines).
  Verify `git diff --stat origin/master...HEAD` shows 1 file and
  `xlint <pkg>` passes before pushing.
- Update an open PR by force-pushing the same branch.
- CI is 8 checks: 7 cross-builds + `Lint templates`. Triage annotations per file
  (`gh api repos/void-linux/void-packages/check-runs/<id>/annotations`) — lint
  failures whose path is not your template are master noise, not yours.
- Maintainer-only merge; a CLEAN PR waiting is normal. If the maintainer asks to
  merge dependent packages into one PR, build a unified branch with commits in
  dependency order (base first, plugins after).
