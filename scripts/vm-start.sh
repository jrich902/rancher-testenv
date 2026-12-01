#!/bin/bash
# Launch the lab cluster VMs (server first, then agent).
# Idempotent: VMs that are already running are left alone.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

command -v qemu-system-x86_64 >/dev/null || { echo "qemu-system-x86_64 not found — install qemu-system-x86"; exit 1; }

mkdir -p "$LOGS_DIR" "$RUN_DIR"

launch_vm() {
  local name="$1" hostname="$2" cluster_ip="$3" cluster_mac="$4" mgmt_mac="$5" mgmt_port="$6" side="$7"
  local pidfile="$RUN_DIR/rke2-${name}.pid"
  local seed="$SEEDS_DIR/${name}-seed.iso"
  local disk="$DISKS_DIR/${name}.qcow2"
  local fwd="hostfwd=tcp:127.0.0.1:${mgmt_port}-:22"
  local netdev="-netdev socket,id=cluster,listen=127.0.0.1:9000"
  if [ "$side" = "agent" ]; then
    netdev="-netdev socket,id=cluster,connect=127.0.0.1:9000"
  fi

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
    -m "$VM_MEMORY" \
    -smp "$VM_CPUS" \
    "${QEMU_ACCEL[@]}" \
    -display none \
    -serial "file:${LOGS_DIR}/rke2-${name}.log" \
    -drive "file=${disk},if=virtio,format=qcow2" \
    -drive "file=${seed},if=virtio,media=cdrom" \
    -boot order=c \
    $netdev \
    -netdev user,id=mgmt,${fwd} \
    -device "virtio-net-pci,netdev=cluster,mac=${cluster_mac}" \
    -device "virtio-net-pci,netdev=mgmt,mac=${mgmt_mac}" \
    -machine graphics=off \
    -pidfile "$pidfile" \
    -daemonize
  echo "rke2-${name}: started (pid $(cat "$pidfile" 2>/dev/null || echo '?'))"
}

# Server first, then agent (agent connects to the server's socket listener).
launch_vm server rke2-server "$SERVER_IP" "$SERVER_MAC" "$SERVER_MGMT_MAC" "$SERVER_SSH_PORT" server

# Wait for the server's cluster socket to accept connections before launching the agent.
echo "waiting for server cluster socket on 127.0.0.1:9000 ..."
for i in $(seq 1 60); do
  if (exec 3<>/dev/tcp/127.0.0.1/9000) 2>/dev/null; then
    echo "cluster socket listening"; break
  fi
  sleep 1
done

launch_vm agent rke2-agent "$AGENT_IP" "$AGENT_MAC" "$AGENT_MGMT_MAC" "$AGENT_SSH_PORT" agent

echo "VMs up. SSH via:"
echo "  server: ssh -i ~/.ssh/id_ed25519 -p ${SERVER_SSH_PORT} ubuntu@127.0.0.1"
echo "  agent:  ssh -i ~/.ssh/id_ed25519 -p ${AGENT_SSH_PORT} ubuntu@127.0.0.1"
