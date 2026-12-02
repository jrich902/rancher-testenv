#!/bin/bash
# Shared config for the Rancher RKE2 on QEMU lab cluster.
# Sourced by the scripts in this directory.

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PROJECT_DIR

# Distro selection. Two variants of the local lab are supported:
#   DISTRO=ubuntu (default) — Ubuntu 24.04 cloud image, "ubuntu" guest user
#   DISTRO=debian           — Debian 12 (bookworm) cloud image, "debian" user
# Every piece of the toolchain (base image, disks, seeds, inventory user,
# SSH user) is selected from this variable, so
#   make <target> DISTRO=debian
# builds the Debian 12 variant and
#   make <target> DISTRO=ubuntu
# builds the Ubuntu 24.04 variant (the default).
#
# A persistent default can be kept in a `.env` file at the repository root
# (see .env.example) so the selection does not need to be passed on every
# command. Resolution order everywhere:
#   1. environment / explicit make command line (wins)
#   2. .env (repo root) — sets only keys not already set in the environment
#   3. built-in default (ubuntu)
# The .env loader runs before this block so every script inherits it.
if [ -f "$PROJECT_DIR/.env" ]; then
  while IFS='=' read -r key value || [ -n "$key" ]; do
    key="${key#"${key%%[![:space:]]*}"}"
    key="${key%"${key##*[![:space:]]}"}"
    [[ -z "$key" || "$key" == \#* ]] && continue
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    [[ -z "$value" ]] && continue
    value="${value#\"}"; value="${value%\"}"
    value="${value#\'}"; value="${value%\'}"
    if [[ -z "${!key+x}" ]]; then
      printf -v "$key" '%s' "$value"
      export "$key"
    fi
  done < "$PROJECT_DIR/.env"
fi
DISTRO="${DISTRO:-ubuntu}"
case "$DISTRO" in
  ubuntu)
    BASE_IMAGE="$PROJECT_DIR/vm/base/ubuntu-24.04-server-cloudimg-amd64.img"
    BASE_URL="https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-amd64.img"
    BASE_SHA512="a4522881be8c71c3d656a377099055910907f3a35766c55146dc674b38c0704bae6811d89d511ac0d5f485d408708a61080e8b2486978608c9286efa6a4bf039"
    DEFAULT_USER="ubuntu"
    USER_GECOS="Ubuntu"
    ;;
  debian)
    BASE_IMAGE="$PROJECT_DIR/vm/base/debian-12-generic-amd64.qcow2"
    BASE_URL="https://cloud.debian.org/images/cloud/bookworm/latest/debian-12-generic-amd64.qcow2"
    BASE_SHA512="2be00f35e3004397f884aa62727c6e5821a4e1977ea11fd6d981b9478c9b33244251fa9fed664b2801407757459ec6f34f48b677c602adb84facbb0b243e6159"
    DEFAULT_USER="debian"
    USER_GECOS="Debian 12"
    ;;
  *)
    echo "scripts/common.sh: unknown DISTRO='$DISTRO' (expected 'ubuntu' or 'debian')" >&2
    exit 1
    ;;
esac

# Host OS detection. Every script that installs or invokes host-side
# tooling reads HOST_OS to choose between Homebrew (macOS) and apt (Linux).
# Override with the HOST_OS environment variable (or OS, for good measure);
# otherwise fall back to `uname -s`. Normalized to a lowercase family enum:
#   linux  — any Linux host (apt toolchain)
#   macos  — macOS host (Homebrew toolchain)
# Unknown values are a hard error rather than a silent fallback, so a
# typo cannot quietly select the wrong installer.
HOST_OS="${HOST_OS:-${OS:-$(uname -s)}}"
case "$(printf '%s' "$HOST_OS" | tr '[:upper:]' '[:lower:]')" in
  linux|ubuntu|debian) HOST_OS="linux" ;;
  darwin|macos|osx)    HOST_OS="macos" ;;
  *)
    echo "scripts/common.sh: unknown HOST_OS='$HOST_OS' (expected 'linux' or 'macos')" >&2
    exit 1
    ;;
esac

# Host architecture, normalized to amd64|arm64 (drives the terraform binary
# platform and the install hints in preflight).
HOST_ARCH="${HOST_ARCH:-$(uname -m)}"
case "$HOST_ARCH" in
  arm64|aarch64)  HOST_ARCH="arm64" ;;
  x86_64|amd64)   HOST_ARCH="amd64" ;;
  *)
    echo "scripts/common.sh: unknown HOST_ARCH='$HOST_ARCH' (expected 'arm64' or 'amd64')" >&2
    exit 1
    ;;
esac
export HOST_OS HOST_ARCH

# Portable host-side helpers. Linux and macOS diverge on `sha512sum`,
# `shasum`, `stat` and `df`; everything that reads the host fs goes through
# these so the gap is closed in one place.
sha512_of() {
  if [ "$HOST_OS" = "macos" ]; then
    shasum -a 512 "$1" | cut -d' ' -f1
  else
    sha512sum "$1" | cut -d' ' -f1
  fi
}

sha256_of() {
  if [ "$HOST_OS" = "macos" ]; then
    shasum -a 256 "$1" | cut -d' ' -f1
  else
    sha256sum "$1" | cut -d' ' -f1
  fi
}

stat_bytes() {
  if [ "$HOST_OS" = "macos" ]; then
    stat -f%z "$1"
  else
    stat -c%s "$1"
  fi
}

# Available GiB on the filesystem containing $1, rounded down (parsed from
# the 1024-block count so it works on both GNU df -k and BSD df -k).
df_avail_gb() {
  local kb
  kb="$(df -k "$1" | tail -1 | awk '{print $4}')"
  echo $(( kb / 1048576 ))
}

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

export PROJECT_DIR BASE_IMAGE BASE_URL BASE_SHA512 DISTRO DEFAULT_USER USER_GECOS CLUSTER_SUBNET CLUSTER_MASK SERVER_IP AGENT_IP
export NEXUS_IP NEXUS_MAC NEXUS_MGMT_MAC NEXUS_SSH_PORT NEXUS_PORT DOCKER_PROXY_REPO_NAME RAW_PROXY_REPO_NAME RAW_PROXY_REMOTE_URL NEXUS_ADMIN_PASSWORD
export MCAST_ADDRESS MCAST_PORT MCAST_NETDEV
export SERVER_MAC AGENT_MAC SERVER_MGMT_MAC AGENT_MGMT_MAC NEXUS_MAC NEXUS_MGMT_MAC
export SERVER_SSH_PORT AGENT_SSH_PORT NEXUS_SSH_PORT VM_CPUS VM_MEMORY VM_DISK_SIZE VM_CPU VM_ARCH
export NEXUS_VM_CPUS NEXUS_VM_MEMORY NEXUS_VM_DISK_SIZE
export VM_DIR DISKS_DIR SEEDS_DIR LOGS_DIR RUN_DIR HOST_SSH_KEY HOST_SSH_KEY_PUB
