#!/bin/bash
# Shared config for the Rancher RKE2 on QEMU lab cluster.
# Sourced by the scripts in this directory.

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PROJECT_DIR

BASE_IMAGE="$PROJECT_DIR/vm/base/ubuntu-24.04-server-cloudimg-amd64.img"
BASE_URL="https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-amd64.img"

# Network layout
CLUSTER_SUBNET="192.168.123.0/24"
CLUSTER_MASK="255.255.255.0"
SERVER_IP="192.168.123.10"
AGENT_IP="192.168.123.11"
SERVER_MAC="52:54:00:aa:bb:10"
AGENT_MAC="52:54:00:aa:bb:11"
SERVER_MGMT_MAC="52:54:00:99:01:10"
AGENT_MGMT_MAC="52:54:00:99:01:11"

# Host forwards (SSH into the VMs)
SERVER_SSH_PORT="${SERVER_SSH_PORT:-10022}"
AGENT_SSH_PORT="${AGENT_SSH_PORT:-10023}"

# VM sizing
VM_CPUS="${VM_CPUS:-2}"
VM_MEMORY="${VM_MEMORY:-4096}"   # MB
VM_DISK_SIZE="${VM_DISK_SIZE:-16G}"
# CPU model. The RKE2/calico/coredns images are built for x86-64-v2
# (SSE4.2/POPCNT/…), which the default qemu64 model does not advertise, so the
# default (host) passes the host CPU straight through KVM. Override with a
# concrete model such as `x86-64-v2`, `qemu64,+sse4.2,+popcnt`, or `host`.
VM_CPU="${VM_CPU:-host}"
VM_ARCH=""

# Where things live
VM_DIR="$PROJECT_DIR/vm"
DISKS_DIR="$VM_DIR/disks"
SEEDS_DIR="$VM_DIR/seeds"
LOGS_DIR="$PROJECT_DIR/logs"
RUN_DIR="$PROJECT_DIR/.run"
SOCKET_DIR="$RUN_DIR/socket"
SOCKET_PATH="$SOCKET_DIR/cluster.sock"

# Host SSH key the VMs accept (public half is injected into the cloud-init seed)
HOST_SSH_KEY="${HOME}/.ssh/id_ed25519"
HOST_SSH_KEY_PUB="${HOST_SSH_KEY}.pub"

export PROJECT_DIR BASE_IMAGE BASE_URL CLUSTER_SUBNET CLUSTER_MASK SERVER_IP AGENT_IP
export SERVER_MAC AGENT_MAC SERVER_MGMT_MAC AGENT_MGMT_MAC
export SERVER_SSH_PORT AGENT_SSH_PORT VM_CPUS VM_MEMORY VM_DISK_SIZE VM_CPU VM_ARCH
export VM_DIR DISKS_DIR SEEDS_DIR LOGS_DIR RUN_DIR SOCKET_DIR SOCKET_PATH HOST_SSH_KEY HOST_SSH_KEY_PUB
