#!/bin/bash
# Generate the cloud-init seed ISO for one VM.
# Usage: generate-seed.sh <name> <hostname> <cluster-ip> <cluster-mac> <mgmt-mac>
#   <name>         internal key: server|agent
#   <hostname>     hostname cloud-init should set
#   <cluster-ip>   static IP on the socket-netdev cluster NIC
#   <cluster-mac>  MAC of the cluster NIC
#   <mgmt-mac>     MAC of the mgmt (slirp) NIC
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

NAME="$1"; HOSTNAME="$2"; CLUSTER_IP="$3"; CLUSTER_MAC="$4"; MGMT_MAC="$5"

SEED_DIR="$SEEDS_DIR"
OUT_ISO="$SEED_DIR/${NAME}-seed.iso"
mkdir -p "$SEED_DIR"

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

# Public SSH key injected into cloud-init.
PUBKEY="$(cat "$HOST_SSH_KEY_PUB")"

# user-data: plain cloud-config (schema-validated against cloud-config v1).
# no network: block here -- the network stage never reads one; it reads the
# seed's network-config file (see below).
cat > "$WORKDIR/user-data.yaml" << YAML
#cloud-config
hostname: ${HOSTNAME}
manage_etc_hosts: true
ssh_pwauth: false
chpasswd:
  expire: false
  users:
    - name: ubuntu
      password: ubuntu
users:
  - name: ubuntu
    gecos: Ubuntu
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    ssh_authorized_keys:
      - "${PUBKEY}"
# The boot stalls before sshd comes up if systemd-networkd-wait-online keeps
# waiting for network-online.target after cloud-init has already applied the
# real config, so disable it (network comes up from the network stage above).
runcmd:
  - systemctl disable systemd-networkd-wait-online
YAML

# network-config: a Format v2 document, supplied to cloud-init via the seed's
# network-config file (cloud-localds -N). Matching by MAC keeps this robust to
# kernel naming; mgmt-nic uses DHCP on the slirp NAT.
cat > "$WORKDIR/network-config.yaml" << YAML
version: 2
renderer: networkd
ethernets:
  cluster-nic:
    match:
      macaddress: "${CLUSTER_MAC}"
    addresses:
      - ${CLUSTER_IP}/24
  mgmt-nic:
    match:
      macaddress: "${MGMT_MAC}"
    dhcp4: true
YAML

cloud-localds "$OUT_ISO" "$WORKDIR/user-data.yaml" -N "$WORKDIR/network-config.yaml"
echo "seed: $OUT_ISO"
