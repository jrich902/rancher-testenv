#!/bin/bash
# Stop and remove the lab cluster: VMs, disks, seeds, pidfiles, logs, and the
# generated inventory. Keeps the downloaded base image by default.
# Usage: teardown-vms.sh [--wipe-base]
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

WIPE_BASE=0
for arg in "$@"; do
  case "$arg" in
    --keep-base|--keep-base=0|--keep-base=1) : ;;  # accepted; base is kept by default
    --wipe-base) WIPE_BASE=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

"$(dirname "${BASH_SOURCE[0]}")/vm-stop.sh" || true

echo "removing VMs, disks, seeds, pidfiles, logs, inventory..."
rm -rf "$DISKS_DIR" "$SEEDS_DIR" "$RUN_DIR" "$LOGS_DIR" "$PROJECT_DIR/inventory"

if [ "$WIPE_BASE" -eq 1 ]; then
  rm -rf "$VM_DIR/base"
  echo "base image removed"
else
  echo "base image kept: $VM_DIR/base"
fi

echo "teardown complete"
