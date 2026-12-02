#!/bin/bash
# Preflight checks for the lab cluster. Exits non-zero on the first hard failure.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

fail=0
note()  { printf '  [ok]   %s\n' "$1"; }
warn()  { printf '  [warn] %s\n' "$1"; }
fail()  { printf '  [FAIL] %s\n' "$1"; fail=1; }

# Host-OS-appropriate install hint, so the error message matches the package
# manager the host actually uses.
if [ "$HOST_OS" = "macos" ]; then
  TOOL_HINT="brew install qemu cdrtools ansible ruby unzip curl"
else
  TOOL_HINT="sudo apt-get install qemu-system-x86 qemu-utils cloud-image-utils ansible ruby-full build-essential"
fi

echo "== Host tools =="
for cmd in qemu-system-x86_64 qemu-img cloud-localds ansible-playbook ruby bundle ssh; do
  if command -v "$cmd" >/dev/null 2>&1; then note "$cmd";
  elif [ "$cmd" = "bundle" ]; then warn "bundle (install ruby + bundler — brew install ruby && gem install bundler on macOS)";
  else fail "$cmd (install via: $TOOL_HINT)"; fi
done

# Terraform is only needed for the production-shape mock validation, so it is
# a warning, not a hard failure.
if command -v terraform >/dev/null 2>&1; then
  note "terraform ($(terraform version 2>/dev/null | head -n1))"
else
  warn "terraform not found — terraform/ validation will not run (install via scripts/install-as-root.sh)"
fi

echo "== Hardware / KVM =="
if [ "$HOST_OS" = "macos" ]; then
  # macOS has no KVM device; user-mode emulation (TCG) is the only option.
  warn "no /dev/kvm on macOS — VMs run under TCG software emulation (slow); consider UTM/Lima/VMware for speed"
elif [ -w /dev/kvm ]; then
  note "/dev/kvm writable"
else
  warn "/dev/kvm not writable — VMs will be slow (use TCG emulation)"
fi

echo "== SSH key =="
if [ -f "$HOST_SSH_KEY" ] && [ -f "$HOST_SSH_KEY_PUB" ]; then note "$HOST_SSH_KEY"; else fail "missing $HOST_SSH_KEY (run: ssh-keygen -t ed25519 -f $HOST_SSH_KEY -N '')"; fi

echo "== Base image =="
if [ -f "$BASE_IMAGE" ]; then
  note "$BASE_IMAGE ($(du -h "$BASE_IMAGE" | cut -f1))"
else
  warn "base image missing — scripts/create-disks.sh will not work until it is present"
  echo "       (expected: $(basename "$BASE_IMAGE") at vm/base/, DISTRO=${DISTRO})"
fi

echo "== Ports (in use = VMs likely already running) =="
for port in "$SERVER_SSH_PORT" "$AGENT_SSH_PORT" "$NEXUS_SSH_PORT" "$MCAST_PORT"; do
  if (exec 3<>/dev/tcp/127.0.0.1/$port) 2>/dev/null; then
    warn "port $port already in use (VMs likely already running)"
  else
    note "port $port free"
  fi
done

echo "== Disk space (need >= 12G free on project fs) =="
avail="$(df_avail_gb "$PROJECT_DIR")"
if [ "$avail" -ge 12 ]; then note "~${avail} GB free"; else fail "only ~${avail} GB free, need >= 12 GB"; fi

echo
if [ "$fail" -ne 0 ]; then
  echo "preflight FAILED — see above"
  exit 1
fi
echo "preflight OK"
