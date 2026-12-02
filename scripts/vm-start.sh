#!/bin/bash
# Launch the lab cluster VMs. Nexus first (the cluster pulls artifacts through
# it), then server, then agent. Idempotent: VMs that are already running are
# left alone.
#
# Topology: all three VMs share a multicast socket netdev (port 9001) as their
# cluster NIC. Simple broadcast/multicast routing inside the segment — every
# host is reachable L2, containerd pulls and the raw tarball proxy both
# traverse it, and Nexus sits behind the same segment with only its mgmt NIC
# exposed to the host.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

command -v qemu-system-x86_64 >/dev/null || { echo "qemu-system-x86_64 not found — install $([ "$HOST_OS" = macos ] && echo "qemu (brew install qemu)" || echo "qemu-system-x86")"; exit 1; }

if [ "$HOST_OS" = "macos" ]; then
  cat >&2 <<'MSG'
NOTE: macOS has no KVM — expect slow TCG software emulation. Long first boots are normal.
  The cloud image is x86_64 (no arm64 variant is wired up); consider UTM or Lima
  if throughput matters. That is a host-side choice — the guest tooling is unchanged.
MSG
fi

mkdir -p "$LOGS_DIR" "$RUN_DIR"

launch_vm() {
  local name="$1" hostname="$2" cluster_ip="$3" cluster_mac="$4" mgmt_mac="$5" mgmt_port="$6" side="$7"
  local cpus="$8" memory="$9"
  local pidfile="$RUN_DIR/rke2-${name}.pid"
  local seed="$SEEDS_DIR/${name}-seed.iso"
  local disk="$DISKS_DIR/${name}.qcow2"
  local fwd="hostfwd=tcp:127.0.0.1:${mgmt_port}-:22"

  if [ -f "$pidfile" ] && kill -0 "$(cat "$pidfile")" 2>/dev/null; then
    echo "rke2-${name}: already running (pid $(cat "$pidfile"))"
    return 0
  fi

  if [ ! -f "$seed" ]; then
    echo "seed missing for rke2-${name}: $seed (run scripts/generate-seed.sh)"; exit 1
  fi
  if [ ! -f "$disk" ]; then
    echo "disk missing for rke2-${name}: $disk (run scripts/create-disks.sh)"; exit 1
  fi

  if [ -w /dev/kvm ]; then
    # Hardware-accelerated KVM with the host CPU (passes through x86-64-v2+
    # features such as SSE4.2/POPCNT/AVX2 that the RKE2 images need).
    QEMU_ACCEL=(--enable-kvm -cpu host)
  else
    # Software emulation fallback. Pick a generic model that at least advertises
    # x86-64-v2 (SSE4.2 + POPCNT), which the image builds assume.
    QEMU_ACCEL=(-cpu x86-64-v2)
  fi

  echo "launching rke2-${name} ..."
  qemu-system-x86_64 \
    -name "rke2-${name}" \
    -m "${memory}" \
    -smp "${cpus}" \
    "${QEMU_ACCEL[@]}" \
    -display none \
    -serial "file:${LOGS_DIR}/rke2-${name}.log" \
    -drive "file=${disk},if=virtio,format=qcow2" \
    -drive "file=${seed},if=virtio,media=cdrom" \
    -boot order=c \
    ${MCAST_NETDEV} \
    -netdev user,id=mgmt,${fwd} \
    -device "virtio-net-pci,netdev=cluster,mac=${cluster_mac}" \
    -device "virtio-net-pci,netdev=mgmt,mac=${mgmt_mac}" \
    -machine graphics=off \
    -pidfile "$pidfile" \
    -daemonize
  echo "rke2-${name}: started (pid $(cat "$pidfile" 2>/dev/null || echo '?'))"
}

# Nexus first — the cluster pulls artifacts through it, so it must be up before
# the server boots (the server must not start its containerd/images without a
# reachable mirror).
launch_vm nexus nexus-vm "$NEXUS_IP" "$NEXUS_MAC" "$NEXUS_MGMT_MAC" "$NEXUS_SSH_PORT" nexus "$NEXUS_VM_CPUS" "$NEXUS_VM_MEMORY"

# Then the cluster itself.
launch_vm server rke2-server "$SERVER_IP" "$SERVER_MAC" "$SERVER_MGMT_MAC" "$SERVER_SSH_PORT" server "$VM_CPUS" "$VM_MEMORY"
launch_vm agent rke2-agent "$AGENT_IP" "$AGENT_MAC" "$AGENT_MGMT_MAC" "$AGENT_SSH_PORT" agent "$VM_CPUS" "$VM_MEMORY"

echo "VMs up. SSH via:"
echo "  server: ssh -i ~/.ssh/id_ed25519 -p ${SERVER_SSH_PORT} ${DEFAULT_USER}@127.0.0.1"
echo "  agent:  ssh -i ~/.ssh/id_ed25519 -p ${AGENT_SSH_PORT} ${DEFAULT_USER}@127.0.0.1"
echo "  nexus:  ssh -i ~/.ssh/id_ed25519 -p ${NEXUS_SSH_PORT} ${DEFAULT_USER}@127.0.0.1"
