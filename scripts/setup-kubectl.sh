#!/bin/bash
# Make kubectl usable directly by the ${DEFAULT_USER} user on the server VM.
#
# The rke2 tree is root-owned (data/ and the bin binaries are 0750/0750,
# /etc/rancher/rke2/* is 0600), and the stig task in the rke2-ansible role
# re-asserts those modes on every converge, so this must run after a
# converge (or after the playbook was run by hand).
#
# What it sets up (all idempotent):
#   - /var/lib/rancher, /var/lib/rancher/rke2, /var/lib/rancher/rke2/data
#     and the version dir are made traversable (0755), so the ${DEFAULT_USER}
#     user can walk the path — the parents too, not just the leaves
#   - the kubectl binary is 0755
#   - /usr/local/bin/kubectl symlinks to the rke2 kubectl binary
#   - ~/.kube/config is a fresh snapshot of /etc/rancher/rke2/rke2.yaml
#     (mode 600, owned by ${DEFAULT_USER}) so the ${DEFAULT_USER} user can talk to the API
#
# certs rotate after long-running server restarts; if `kubectl` fails to
# load the kubeconfig, re-run this script to refresh the snapshot.
#
# Runs over ssh from the host, as the ${DEFAULT_USER} user (with NOPASSWD sudo on
# the guest). Intended to be re-run after `make converge`; `make converge`
# chains it automatically.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519}"
SSH_OPTS="-i $SSH_KEY -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o PreferredAuthentications=publickey,keyboard-interactive -o KbdInteractiveAuthentication=no"
ssh_base="ssh $SSH_OPTS -o BatchMode=yes -p ${SERVER_SSH_PORT} ${DEFAULT_USER}@127.0.0.1"

# Fail fast and clearly if the server VM is unreachable.
if ! ssh $SSH_OPTS -o BatchMode=yes -o ConnectTimeout=5 -p "${SERVER_SSH_PORT}" ${DEFAULT_USER}@127.0.0.1 true; then
  echo "cannot reach rke2-server over ssh on port ${SERVER_SSH_PORT}; is 'make vm-start' up?" >&2
  exit 1
fi

kube_user="${DEFAULT_USER}"
# Pass the user to the remote shell as an env assignment (the host cannot
# substitute it inside the quoted heredoc), with the value quoted so it
# survives ssh's concatenation of the remote command line.
ssh $SSH_OPTS -p "${SERVER_SSH_PORT}" ${DEFAULT_USER}@127.0.0.1 \
  "DEFAULT_USER=\"${kube_user}\" bash -s" <<'SCRIPT'
set -euo pipefail

# Fail fast and clearly if the requested user is not present on this host.
if ! id -u "$DEFAULT_USER" >/dev/null 2>&1; then
  echo "guest user '${DEFAULT_USER}' not found on rke2-server" >&2
  exit 1
fi

ver_dir="$(sudo /bin/bash -c 'ls -d /var/lib/rancher/rke2/data/v* | head -1' 2>/dev/null)"
if [ -z "$ver_dir" ]; then
  echo "no rke2 version dir found under /var/lib/rancher/rke2/data" >&2
  exit 1
fi

# Make the tree traversable and executable for the ${DEFAULT_USER} user —
# the parent dirs too: /var/lib/rancher and /var/lib/rancher/rke2 are 0750/0750
# or 0700 by default, and traversal fails before the leaf modes matter.
sudo chmod 0755 /var/lib/rancher /var/lib/rancher/rke2 /var/lib/rancher/rke2/data
sudo chmod 0755 "$ver_dir" "$ver_dir/bin"
sudo chmod 0755 "$ver_dir/bin/kubectl"

# Convenience symlink so `kubectl` resolves without a full path.
sudo ln -sf /var/lib/rancher/rke2/bin/kubectl /usr/local/bin/kubectl

# kubeconfig snapshot for the ${DEFAULT_USER} user (owned by ${DEFAULT_USER}, mode 600).
sudo mkdir -p /home/${DEFAULT_USER}/.kube
sudo cp /etc/rancher/rke2/rke2.yaml /home/${DEFAULT_USER}/.kube/config
sudo chown ${DEFAULT_USER}:${DEFAULT_USER} /home/${DEFAULT_USER}/.kube /home/${DEFAULT_USER}/.kube/config
sudo chmod 600 /home/${DEFAULT_USER}/.kube/config

echo "kubectl access: OK"
SCRIPT

echo "kubectl access asserted on rke2-server (${SERVER_SSH_PORT}); refresh the kubeconfig snapshot with: make kubectl-setup"
