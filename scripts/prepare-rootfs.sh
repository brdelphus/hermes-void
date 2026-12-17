#!/bin/sh
# Fetch a Void Linux ROOTFS tarball and repack it for the image build.
#
#   ARCH=arm64|amd64 ./scripts/prepare-rootfs.sh
#
# The original tarball carries /proc, /sys, /dev and /run; builders may refuse
# to chown those paths (they are bind mounts inside the builder) and the
# container runtime provides them anyway, so they are stripped here, once.
# The repacked file is named void-<ARCH>-ROOTFS.tar.gz and is what the
# Dockerfile picks up via ADD void-${TARGETARCH}-ROOTFS.tar.gz.
set -eu

CACHE="${CACHE:-$HOME/.cache/hermes-void}"
ARCH="${ARCH:-arm64}"
case "$ARCH" in
  arm64|aarch64) VOID_ARCH=aarch64; NORM=arm64 ;;
  amd64|x86_64)  VOID_ARCH=x86_64;  NORM=amd64 ;;
  *) echo "unsupported ARCH: $ARCH (use arm64 or amd64)" >&2; exit 1 ;;
esac
SNAPSHOT="${SNAPSHOT:-20250202}"
URL="${URL:-https://repo-default.voidlinux.org/live/current/void-${VOID_ARCH}-ROOTFS-${SNAPSHOT}.tar.xz}"
OUT="$CACHE/void-${NORM}-ROOTFS.tar.gz"

mkdir -p "$CACHE"
if [ -f "$OUT" ]; then
  echo "already cached: $OUT"
  exit 0
fi

echo "==> fetching $URL"
curl -fsSL --retry 3 -o "$CACHE/orig.tar.xz" "$URL"

echo "==> repacking without /proc /sys /dev /run"
rm -rf "$CACHE/root"
mkdir -p "$CACHE/root"
tar -xJf "$CACHE/orig.tar.xz" -C "$CACHE/root" \
  --exclude='./dev/*' --exclude='./sys/*' --exclude='./proc/*' --exclude='./run/*' 2>/dev/null || true
rm -rf "$CACHE/root/dev" "$CACHE/root/sys" "$CACHE/root/proc" "$CACHE/root/run"
tar -czf "$OUT" --owner=root --group=root -C "$CACHE/root" .
rm -rf "$CACHE/root" "$CACHE/orig.tar.xz"
ls -lh "$OUT"
