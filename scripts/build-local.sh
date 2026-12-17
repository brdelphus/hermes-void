#!/bin/sh
# Build and push the Void-based Hermes image for one or more architectures.
#
#   IMAGE=ghcr.io/you/hermes-void ./scripts/build-local.sh [tag] [hermes-ref]
#
# Environment:
#   IMAGE       image repository (required), e.g. ghcr.io/you/hermes-void
#   ARCHES      space-separated platforms (default: "amd64 arm64"). The host
#               arch builds natively; a foreign arch needs qemu binfmt
#               (./scripts/register-binfmt.sh on an x86_64 host).
#   CTX, CACHE  build context / download cache directories
#   PUSH=0      build only, skip pushing (default: push)
#
# Each arch is built and pushed as <IMAGE>:<tag>-<arch>, then a manifest list
# <IMAGE>:<tag> referencing both is created and pushed.
#
# Requirements: podman (rootless is fine), podman login to the target registry.
#
# Why not kaniko: kaniko does NOT chroot into the image it is building. Every
# RUN executes with the builder's own loader, so the Void binaries unpacked from
# the ROOTFS run against the builder's glibc and xbps-install dies with
# "version `GLIBC_2.38' not found". podman + binfmt_misc executes each RUN
# *inside* the rootfs (under emulation for the foreign arch).
set -eu

TAG="${1:-v1.0.6-void9}"
# Upstream release cloned into the image; the tag names it after the void rev.
HERMES_REF="${2:-${TAG%%-void*}}"
IMAGE="${IMAGE:?set IMAGE to the image repository, e.g. ghcr.io/you/hermes-void}"
ARCHES="${ARCHES:-amd64 arm64}"
PUSH="${PUSH:-1}"
PROJECT="$(cd "$(dirname "$0")/.." && pwd)"
CTX="${CTX:-$HOME/.cache/hermes-void/buildctx}"
LOG_DIR="${LOG_DIR:-$HOME/.local/state/hermes-void}"
CACHE="${CACHE:-$HOME/.cache/hermes-void}"
export CACHE

mkdir -p "$LOG_DIR" "$CTX"

for arch in $ARCHES; do
  echo "==> rootfs $arch"
  ARCH="$arch" "$PROJECT/scripts/prepare-rootfs.sh"
  # install(1), not cp: interactive shells may alias cp to `cp -i`, which
  # silently skips the overwrite and leaves the builder on the previous file.
  install -m 644 "$CACHE/void-${arch}-ROOTFS.tar.gz" "$CTX/"
done
install -m 644 "$PROJECT/image/Dockerfile" "$PROJECT/image/entrypoint.sh" "$PROJECT/image/hermes-run.sh" "$CTX/"
# Skills shipped with the image: SKILL.md trees only, never bytecode.
rm -rf "$CTX/skills"
mkdir -p "$CTX/skills"
tar -C "$PROJECT/skills" --exclude "__pycache__" --exclude "*.pyc" -cf - . | tar -C "$CTX/skills" -xf -

for arch in $ARCHES; do
  case "$arch" in
    amd64) platform=linux/amd64 ;;
    arm64) platform=linux/arm64 ;;
    *) echo "unsupported arch: $arch" >&2; exit 1 ;;
  esac
  dest="$IMAGE:$TAG-$arch"
  log="$LOG_DIR/build-${TAG}-${arch}.log"
  echo "==> podman build $dest ($platform)"
  podman build \
    --platform "$platform" \
    --format docker \
    --build-arg "TARGETARCH=${arch}" \
    --build-arg "HERMES_REF=${HERMES_REF}" \
    -t "$dest" \
    -f "$CTX/Dockerfile" \
    "$CTX" >"$log" 2>&1 || { echo "build FAILED ($arch) — last lines:"; tail -20 "$log"; exit 1; }
  if [ "$PUSH" = "1" ]; then
    echo "==> push $dest"
    podman push "$dest"
  fi
done

if [ "$PUSH" = "1" ]; then
  list="$IMAGE:$TAG"
  podman manifest rm "$list" >/dev/null 2>&1 || true
  podman manifest create "$list"
  for arch in $ARCHES; do
    podman manifest add "$list" "$IMAGE:$TAG-$arch"
  done
  echo "==> push manifest $list"
  podman manifest push --all "$list" "docker://$list"
  echo "==> done: $list"
fi
