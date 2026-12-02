#!/bin/bash
# One-shot root installer for the lab cluster.
# Run with sudo, e.g.:
#   sudo bash scripts/install-as-root.sh
#
# Installs everything needed to build and run the cluster. Review first —
# every package is from the host distro's apt archive (Ubuntu 26.04 or
# later). The sanity check at the bottom prints the running distro so the
# claim is verifiable at runtime rather than hardcoded here.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "must run as root (sudo bash $0)" >&2
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive

apt-get update

# QEMU: system emulator + qcow2 tooling
# cloud-image-utils: cloud-localds for building per-VM cloud-init seed ISOs
# ansible: playbook engine (Debian package ships ansible-core + ansible.builtin)
# ruby-full + bundler + build-essential: Serverspec (the v2/Ruby RSpec stack)
# build-essential: native C extensions for the Ruby gems (e.g. ffi)
# libssl-dev: headers needed by the openssl gem, which net-ssh (a serverspec
# dependency) compiles against. Without it `make deps` fails with
# "OpenSSL library could not be found".
apt-get install -y --no-install-recommends \
  qemu-system-x86 \
  qemu-utils \
  cloud-image-utils \
  ansible \
  ruby-full \
  bundler \
  build-essential \
  libssl-dev \
  curl \
  unzip

# Terraform: not in the Ubuntu apt archive, so install the pinned release
# binary directly (sha256-verified against the published checksums file).
# Idempotent + version-guarded: re-runs skip the download when the pinned
# version is already installed (it is plausible some other tool brings a
# different Terraform in, so the guard checks the exact pin, not presence).
TERRAFORM_VERSION="1.17.2"
TERRAFORM_SHA256="e6f16b2f0b137ee5729caa8c4e79a3bae4ee261acd198a1fcfa8584a6296605b"

installed_terraform_version() {
  command -v terraform >/dev/null 2>&1 || return 1
  terraform version 2>/dev/null | head -1 | grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+' | head -1
}

if [ "$(installed_terraform_version || true)" = "v${TERRAFORM_VERSION}" ]; then
  echo "terraform already installed at pinned version v${TERRAFORM_VERSION} — skipping"
else
  echo "installing terraform v${TERRAFORM_VERSION} ..."
  tmpdir="$(mktemp -d)"
  trap 'rm -rf "$tmpdir"' EXIT
  curl -fsSL -o "$tmpdir/terraform.zip" \
    "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_amd64.zip"
  echo "${TERRAFORM_SHA256}  $tmpdir/terraform.zip" | sha256sum -c -
  unzip -o -q "$tmpdir/terraform.zip" -d "$tmpdir"
  install -m 0755 "$tmpdir/terraform" /usr/local/bin/terraform
  rm -rf "$tmpdir"
  trap - EXIT
fi
echo "terraform: $(terraform version | head -1)"

# Sanity check
if [ -r /etc/os-release ]; then
  . /etc/os-release
  echo "distro: ${PRETTY_NAME:-$NAME $VERSION}"
fi
echo "--- tool check ---"
for cmd in qemu-system-x86_64 qemu-img cloud-localds ansible-playbook ruby bundle git ssh terraform; do
  command -v "$cmd" >/dev/null 2>&1 && echo "  ok   $cmd" || echo "  MISSING: $cmd"
done

echo "--- versions ---"
qemu-system-x86_64 --version | head -1
ansible-playbook --version | head -1
ruby --version
bundle --version
terraform version | head -1
