#!/bin/sh
# Register a statically-linked qemu-aarch64 as a binfmt interpreter so that
# `podman build/run --platform linux/arm64` works on an x86_64 host (rootless).
#
# Needs root once per boot: binfmt_misc is a global kernel facility and the
# register file is mode 0200 owned by root:
#
#   sudo ./scripts/register-binfmt.sh
#
# The interpreter must be static: binfmt_misc with the F flag loads it into the
# kernel, so it cannot resolve libraries from the container's own rootfs. Grab
# one without root, e.g.:
#
#   podman pull docker.io/multiarch/qemu-user-static:latest
#   podman create --name q docker.io/multiarch/qemu-user-static:latest
#   podman cp q:/usr/bin/qemu-aarch64-static /usr/local/lib/qemu-aarch64-static
#   podman rm -f q
set -eu

QEMU="${QEMU:-/usr/local/lib/qemu-aarch64-static}"
[ -x "$QEMU" ] || { echo "missing static interpreter: $QEMU"; exit 1; }

mountpoint -q /proc/sys/fs/binfmt_misc || \
  mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc

if [ -f /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
  echo "qemu-aarch64 already registered"
else
  echo ':qemu-aarch64:M::\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:'"$QEMU"':PF' \
    > /proc/sys/fs/binfmt_misc/register
fi

cat /proc/sys/fs/binfmt_misc/qemu-aarch64
