#!/bin/bash
# Generate the Ansible inventory + group vars for the lab cluster.
#
# Inventory lives in ./inventory (project dir). The playbook is run from the
# vendored rke2-ansible/ clone with:
#   ansible-playbook -i <project>/inventory/hosts.yml playbooks/site.yml -b
#
# Layout note: group_vars/ sits next to hosts.yml, which is what the repo's
# docs use. The playbook resolves group_vars/<group>.yml from the inventory dir.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

INV_DIR="$PROJECT_DIR/inventory"
GROUP_VARS="$INV_DIR/group_vars"

# Pinned RKE2 release. The tarball URL is derived from this pin, so the two
# stay in sync by construction. Bump the pin AND the Nexus raw-proxy remoteUrl
# (scripts/common.sh: RAW_PROXY_REMOTE_URL) together.
RKE2_VERSION="v1.36.6+rke2r2"

mkdir -p "$GROUP_VARS"

SSH_KEY="$HOME/.ssh/id_ed25519"

cat > "$INV_DIR/hosts.yml" << YAML
---
rke2_cluster:
  children:
    rke2_servers:
      hosts:
        rke2-server:
          ansible_host: 127.0.0.1
          ansible_port: ${SERVER_SSH_PORT}
          ansible_user: ${DEFAULT_USER}
          ansible_ssh_private_key_file: ${SSH_KEY}
          ansible_ssh_extra_args: "-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
    rke2_agents:
      hosts:
        rke2-agent:
          ansible_host: 127.0.0.1
          ansible_port: ${AGENT_SSH_PORT}
          ansible_user: ${DEFAULT_USER}
          ansible_ssh_private_key_file: ${SSH_KEY}
          ansible_ssh_extra_args: "-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
YAML

cat > "$GROUP_VARS/all.yml" << YAML
---
# Pinned, minimal tweaks for the lab cluster (see README).
rke2_install_version: ${RKE2_VERSION}
# API server address lives on the static cluster VLAN. The playbook reads
# this for the in-cluster join URL so agents connect over the cluster NIC.
rke2_kubernetes_api_server_host: "${SERVER_IP}"
# Use Calico as the CNI. The default canal CNI ships its flexvol init
# container on rancher/hardened-calico:v3.32.2-build20261022, which traps
# (exit code 132 / SIGILL) immediately on this QEMU v2.5+ guest and takes
# pod networking down before CNI can come up. Calico works.
cluster_rke2_config:
  cni: calico
# Containerd pulls through the Nexus docker proxy, not the public registry.
# Path is resolved relative to the playbook dir by the vendored playbook;
# content lives in templates/registries.yaml (mirrors docker.io -> the Nexus
# proxy endpoint, no /v2/ suffix — the bare repo base).
rke2_registry_config_file_path: "{{ playbook_dir }}/../../templates/registries.yaml"
# Tarball download proxied through the Nexus raw proxy so every artifact
# the cluster pulls flows through the repository manager. Reachable from
# both cluster VMs (same cluster subnet as the Nexus VM).
rke2_install_tarball_url: "http://${NEXUS_IP}:${NEXUS_PORT}/repository/${RAW_PROXY_REPO_NAME}/rke2.linux-amd64.tar.gz"
YAML

cat > "$GROUP_VARS/rke2_servers.yml" << YAML
---
# Pin the server's advertised IPs to the static cluster VLAN. Without this,
# rke2 derives node-ip/advertise-address from the default route (the mgmt
# NIC) and agents dial the mgmt address instead of the cluster one.
group_rke2_config:
  advertise-address: "${SERVER_IP}"
  node-ip: "${SERVER_IP}"

# Deploy the Calico addon manifests from templates/addons/ to the first
# server's manifests directory before rke2 starts (this is how RKE2
# consumes HelmChartConfig overrides for its bundled CNI). The manifest
# pins nodeAddressAutodetectionV4 to the Kubernetes node InternalIP so
# calico-node does not autodetect the shared mgmt NIC (slirp NAT).
rke2_manifest_config_directory: "{{ playbook_dir }}/../../templates/addons/"
YAML

cat > "$GROUP_VARS/rke2_agents.yml" << YAML
---
# Token + server join URL are injected automatically by the playbook.
# node-ip pins the kubelet's advertised address to the static cluster VLAN
# (without it, the default route on the mgmt NIC would leak the DHCP IP
# into the cluster).
group_rke2_config:
  node-ip: "${AGENT_IP}"
YAML

echo "wrote:"
echo "  $INV_DIR/hosts.yml"
echo "  $GROUP_VARS/all.yml"
echo "  $GROUP_VARS/rke2_servers.yml"
echo "  $GROUP_VARS/rke2_agents.yml"
