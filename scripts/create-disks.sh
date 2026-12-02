#!/bin/bash
# Create the per-VM qcow2 disks from the base image (idempotent).
# Uses cloud-style overlay: fresh disk that starts empty.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

command -v qemu-img >/dev/null || { echo "qemu-img not found — install qemu-utils"; exit 1; }

mkdir -p "$DISKS_DIR"

for VM in server agent; do
  if [ -f "$DISKS_DIR/${VM}.qcow2" ]; then
    echo "disk exists: $DISKS_DIR/${VM}.qcow2"
    continue
  fi
  qemu-img create -f qcow2 -b "$BASE_IMAGE" -F qcow2 \
    -o size="$VM_DISK_SIZE" \
    "$DISKS_DIR/${VM}.qcow2"
  echo "created: $DISKS_DIR/${VM}.qcow2 (${VM_DISK_SIZE}, backed by base image)"
done

if [ -f "$DISKS_DIR/nexus.qcow2" ]; then
  echo "disk exists: $DISKS_DIR/nexus.qcow2"
else
  qemu-img create -f qcow2 -b "$BASE_IMAGE" -F qcow2 \
    -o size="$NEXUS_VM_DISK_SIZE" \
    "$DISKS_DIR/nexus.qcow2"
  echo "created: $DISKS_DIR/nexus.qcow2 (${NEXUS_VM_DISK_SIZE}, backed by base image)"
fi
