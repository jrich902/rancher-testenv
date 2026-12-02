#!/bin/bash
# Give the host machine (the machine running make) a working kubectl:
# copy the server VM's kubeconfig snapshot to a dedicated host-side file
# and print how to use it against the cluster.
#
# What it sets up (all idempotent):
#   - checks that kubectl is on the host PATH (`make install-root`
#     installs the pinned v1.31.0; anything at that version works)
#   - confirms the server VM is reachable and the in-VM snapshot exists
#     (if not, run `make kubectl-setup` first)
#   - copies that snapshot to ${KUBECTL_HOST_CONFIG} on the host (default:
#     ~/.kube/rancher-testenv, mode 600)
#
# The snapshot is deliberately NOT written to ~/.kube/config — that is the
# main home kubeconfig and often holds another cluster (minikube here).
# It is also NOT the same as the in-VM setup (make kubectl-setup): that
# makes kubectl usable as the guest user inside the server VM; this makes
# it usable as you, on the host.
#
# The snapshot embeds its CA and client certificates
# (certificate-authority-data), so it carries no host-absolute paths.
#
# Usage on the host:
#   ssh -N -L 6443:127.0.0.1:6443 -p 10022 debian@127.0.0.1   # in one terminal
#   kubectl --kubeconfig ~/.kube/rancher-testenv get nodes     # in another
# The port forward is required because the API binds 127.0.0.1:6443
# inside the VM; the forwarding host loopback is what kubectl dials.
#
# certs rotate after long-running server restarts; if kubectl fails to
# connect from the host, re-run `make kubectl-host` to refresh the copy
# (after refreshing the server-side snapshot with `make kubectl-setup`).
#
# Runs from the host. Intended to be re-run after `make kubectl-setup` or
# after a server restart.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519}"
SSH_OPTS="-i $SSH_KEY -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o PreferredAuthentications=publickey,keyboard-interactive -o KbdInteractiveAuthentication=no"

# Host-side kubectl must already exist — the installer (make install-root)
# installs the pinned v1.31.0 plus the rest of the toolchain; anything at
# that version works (e.g. a user-local copy on PATH).
if ! command -v kubectl >/dev/null 2>&1; then
  echo "kubectl not found on the host PATH; install it with: make install-root" >&2
  echo "(on Linux that is sudo-interactive; on macOS it is Homebrew)" >&2
  exit 1
fi
host_kubectl="$(kubectl version --client 2>/dev/null | head -1)"
echo "host kubectl: ${host_kubectl}"

host_config="${KUBECTL_HOST_CONFIG:-$HOME/.kube/rancher-testenv}"

# Fail fast and clearly if the server VM is unreachable.
if ! ssh $SSH_OPTS -o BatchMode=yes -o ConnectTimeout=5 -p "${SERVER_SSH_PORT}" ${DEFAULT_USER}@127.0.0.1 true; then
  echo "cannot reach rke2-server over ssh on port ${SERVER_SSH_PORT}; is 'make vm-start' up?" >&2
  exit 1
fi

# Confirm the in-VM snapshot exists before copying it.
if ! ssh $SSH_OPTS -o BatchMode=yes -o ConnectTimeout=5 -p "${SERVER_SSH_PORT}" ${DEFAULT_USER}@127.0.0.1 \
  "test -f /home/${DEFAULT_USER}/.kube/config"; then
  echo "no kubeconfig snapshot on rke2-server (/home/${DEFAULT_USER}/.kube/config);" >&2
  echo "run 'make kubectl-setup' first" >&2
  exit 1
fi

# Copy the snapshot to the host, keeping the embedded certs.
scp ${SSH_OPTS} -P "${SERVER_SSH_PORT}" \
  "${DEFAULT_USER}@127.0.0.1:/home/${DEFAULT_USER}/.kube/config" "${host_config}"
chmod 600 "${host_config}"

echo "kubectl host config written to: ${host_config} (mode 600, owned by you)"
echo ""
echo "To use it from the host, forward the API port (leave it running in a"
echo "second terminal) and then point kubectl at the snapshot:"
echo ""
echo "  ssh -N -L 6443:127.0.0.1:6443 -p ${SERVER_SSH_PORT} ${DEFAULT_USER}@127.0.0.1"
echo ""
echo "then, in another terminal:"
echo ""
echo "  kubectl --kubeconfig ${host_config} get nodes"
echo ""
echo "Note: 6443 must be free on the host; the API binds 127.0.0.1:6443 inside"
echo "the VM, so the forward's host side is the loopback that kubectl dials."
