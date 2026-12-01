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
  libssl-dev

# Sanity check
if [ -r /etc/os-release ]; then
  . /etc/os-release
  echo "distro: ${PRETTY_NAME:-$NAME $VERSION}"
fi
echo "--- tool check ---"
for cmd in qemu-system-x86_64 qemu-img cloud-localds ansible-playbook ruby bundle git ssh; do
  command -v "$cmd" >/dev/null 2>&1 && echo "  ok   $cmd" || echo "  MISSING: $cmd"
done

echo "--- versions ---"
qemu-system-x86_64 --version | head -1
ansible-playbook --version | head -1
ruby --version
bundle --version
