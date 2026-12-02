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

# Cluster segment: a multicast socket netdev shared by all three VMs.
# QEMU's `-netdev socket` with `mcast=` binds the address and needs no root
# routing (loopback delivery via localaddr=127.0.0.1). Any host is reachable
# L2; containerd pulls and the raw tarball proxy both traverse it.
# Note: the download side of this segment always flows datacenter-internal
# (the cluster is served by Nexus; nothing on the cluster segment talks to
# the host or the mgmt NICs).
MCAST_ADDRESS="230.0.0.1"
MCAST_PORT="9001"
MCAST_NETDEV="-netdev socket,id=cluster,mcast=${MCAST_ADDRESS}:${MCAST_PORT},localaddr=127.0.0.1"

# Nexus repository manager (third VM: the cluster pulls artifacts through it).
# All three VMs share the multicast segment above; the Nexus VM serves
# containerd pulls (docker proxy) and the pinned RKE2 tarball (raw proxy).
NEXUS_IP="192.168.123.20"
NEXUS_MAC="52:54:00:aa:bb:20"
NEXUS_MGMT_MAC="52:54:00:99:01:20"
NEXUS_SSH_PORT="${NEXUS_SSH_PORT:-10024}"
NEXUS_PORT="${NEXUS_PORT:-8081}"
# Shared constants so the inventory, the Nexus seed and the seed's repo
# bootstrap all stay in sync by construction.
#   DOCKER_PROXY_REPO_NAME - repository name the containerd mirror points at
#                           (see templates/registries.yaml).
#   RAW_PROXY_REPO_NAME    - repository name the pinned RKE2 tarball serves
#                           through (see inventory/group_vars/all.yml).
#   RAW_PROXY_REMOTE_URL   - base URL the raw proxy fronts (the pinned GitHub
#                           release assets). The client path is appended onto
#                           it.
#   NEXUS_ADMIN_PASSWORD   - admin password for the Nexus API (set explicitly at
#                           container creation, not left to the image default).
DOCKER_PROXY_REPO_NAME="docker-proxy"
RAW_PROXY_REPO_NAME="rke2-tarball-proxy"
RAW_PROXY_REMOTE_URL="https://github.com/rancher/rke2/releases/download/v1.36.6+rke2r2"
NEXUS_ADMIN_PASSWORD="${NEXUS_ADMIN_PASSWORD:-admin123}"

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

# Dedicated storage for the Nexus VM (same overlay pattern as the other
# disks: a qcow2 backed by the shared base image).
NEXUS_VM_CPUS="${NEXUS_VM_CPUS:-2}"
NEXUS_VM_MEMORY="${NEXUS_VM_MEMORY:-4096}"   # MB
NEXUS_VM_DISK_SIZE="${NEXUS_VM_DISK_SIZE:-20G}"

# Host SSH key the VMs accept (public half is injected into the cloud-init seed)
HOST_SSH_KEY="${HOME}/.ssh/id_ed25519"
HOST_SSH_KEY_PUB="${HOST_SSH_KEY}.pub"

export PROJECT_DIR BASE_IMAGE BASE_URL CLUSTER_SUBNET CLUSTER_MASK SERVER_IP AGENT_IP
export NEXUS_IP NEXUS_MAC NEXUS_MGMT_MAC NEXUS_SSH_PORT NEXUS_PORT DOCKER_PROXY_REPO_NAME RAW_PROXY_REPO_NAME RAW_PROXY_REMOTE_URL NEXUS_ADMIN_PASSWORD
export MCAST_ADDRESS MCAST_PORT MCAST_NETDEV
export SERVER_MAC AGENT_MAC SERVER_MGMT_MAC AGENT_MGMT_MAC NEXUS_MAC NEXUS_MGMT_MAC
export SERVER_SSH_PORT AGENT_SSH_PORT NEXUS_SSH_PORT VM_CPUS VM_MEMORY VM_DISK_SIZE VM_CPU VM_ARCH
export NEXUS_VM_CPUS NEXUS_VM_MEMORY NEXUS_VM_DISK_SIZE
export VM_DIR DISKS_DIR SEEDS_DIR LOGS_DIR RUN_DIR HOST_SSH_KEY HOST_SSH_KEY_PUB
