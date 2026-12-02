#!/bin/bash
# Create the per-VM qcow2 disks from the base image (idempotent, distro-aware).
# Uses cloud-style overlay: fresh disk that starts empty.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

command -v qemu-img >/dev/null || { echo "qemu-img not found — install qemu-utils"; exit 1; }

mkdir -p "$DISKS_DIR"

# Recreate a disk if its backing file doesn't match the distro-selected base:
# switching DISTRO (e.g. ubuntu -> debian) must not silently reuse disks that
# sit backed by the wrong base image.
backing_of() {
  qemu-img info "$1" 2>/dev/null | awk '/^backing file:/{print $3}'
}

ensure_disk() {
  local vm="$1" size="$2"
  local path="$DISKS_DIR/${vm}.qcow2"
  if [ -f "$path" ] && [ "$(backing_of "$path")" = "$BASE_IMAGE" ]; then
    echo "disk exists: $path"
    return
  fi
  # Missing, or backed by the wrong base image (e.g. a previous DISTRO) — recreate.
  rm -f "$path"
  qemu-img create -f qcow2 -b "$BASE_IMAGE" -F qcow2 \
    -o size="$size" \
    "$path"
  echo "created: $path (${size}, backed by $(basename "$BASE_IMAGE"))"
}

ensure_disk server "$VM_DISK_SIZE"
ensure_disk agent  "$VM_DISK_SIZE"
ensure_disk nexus  "$NEXUS_VM_DISK_SIZE"
