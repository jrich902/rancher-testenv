#!/bin/bash
# One-shot host toolchain installer for the lab cluster.
#
# The installer dispatches on the host OS (see scripts/common.sh):
#   Linux  — run as root (sudo bash scripts/install-as-root.sh); installs
#            everything from the host distro's apt archive.
#   macOS  — run as your regular user (bash scripts/install-as-root.sh);
#            installs everything via Homebrew, no root required.
#
# Both paths install the same versions/tools for the lab:
#   qemu (qemu-system-x86_64 + qemu-img), cloud-localds (for the per-VM
#   seed ISOs), ansible (playbook engine), ruby + bundler (serverspec),
#   the pinned terraform release (sha256-verified from the published
#   checksums, per host arch), and the pinned kubectl release (the host-side
#   client for accessing the cluster — same checksum-verified pattern,
#   per host arch).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

if [ "$HOST_OS" = "macos" ]; then
  # Must run as the regular user — everything is installed via Homebrew,
  # which never touches the system with root.
  if [ "$(id -u)" -eq 0 ]; then
    echo "on macOS the installer must run as your regular user — drop the sudo:" >&2
    echo "  bash scripts/install-as-root.sh" >&2
    exit 1
  fi
elif [ "$(id -u)" -ne 0 ]; then
  echo "must run as root (sudo bash scripts/install-as-root.sh)" >&2
  exit 1
fi

# Terraform: not in the Linux apt archive and version-locked to the pinned
# release, so install the release binary directly (checksum-verified against
# the published SHA256SUMS file — one source of truth for every arch).
# Idempotent + version-guarded: re-runs skip the download when the pinned
# version is already installed (it is plausible some other tool brings a
# different Terraform in, so the guard checks the exact pin, not presence).
TERRAFORM_VERSION="1.17.2"

# kubectl: the host-side client for the cluster. Same pattern — pinned
# release, checksum-verified against the published .sha256 sidecar, and
# installed next to the other pinned tools. Same idempotence/version-guard
# rationale as terraform.
KUBECTL_VERSION="1.31.0"

installed_terraform_version() {
  command -v terraform >/dev/null 2>&1 || return 1
  terraform version 2>/dev/null | head -1 | grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+' | head -1
}

installed_kubectl_version() {
  command -v kubectl >/dev/null 2>&1 || return 1
  kubectl version --client 2>/dev/null | head -1 | grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+' | head -1
}

install_terraform() {
  if [ "$(installed_terraform_version || true)" = "v${TERRAFORM_VERSION}" ]; then
    echo "terraform already installed at pinned version v${TERRAFORM_VERSION} — skipping"
    return 0
  fi
  local platform
  case "$HOST_OS" in
    linux)  platform="linux" ;;
    macos)  platform="darwin" ;;
    *)      echo "install-as-root.sh: unsupported HOST_OS '$HOST_OS'" >&2; exit 1 ;;
  esac
  local zip_base="terraform_${TERRAFORM_VERSION}_${platform}_${HOST_ARCH}.zip"
  tmpdir="$(mktemp -d)"
  trap 'rm -rf "$tmpdir"' EXIT
  echo "installing terraform v${TERRAFORM_VERSION} (${platform}/${HOST_ARCH}) ..."
  curl -fsSL -o "$tmpdir/$zip_base" \
    "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/${zip_base}"
  # Verify against the published sums — no hardcoded single-arch sha256
  # to keep in sync when bumping the pin.
  local expected_sha
  expected_sha="$(curl -fsSL "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_SHA256SUMS.txt" \
    | grep -F "$zip_base" | awk '{print $1}')"
  if [ -z "$expected_sha" ]; then
    echo "ERROR: ${zip_base} not found in the published SHA256SUMS" >&2
    return 1
  fi
  local actual_sha
  actual_sha="$(sha256_of "$tmpdir/$zip_base")"
  if [ "$actual_sha" != "$expected_sha" ]; then
    echo "ERROR: sha256 mismatch for ${zip_base}" >&2
    echo "  expected: ${expected_sha}" >&2
    echo "  actual:   ${actual_sha}" >&2
    return 1
  fi
  unzip -o -q "$tmpdir/$zip_base" -d "$tmpdir"
  if [ "$HOST_OS" = "macos" ]; then
    # Keep the pinned binary next to the other Homebrew-installed tools.
    local target="$(brew --prefix)/bin/terraform"
    install -m 0755 "$tmpdir/terraform" "$target"
    echo "terraform installed at: ${target}"
  else
    install -m 0755 "$tmpdir/terraform" /usr/local/bin/terraform
  fi
  rm -rf "$tmpdir"
  trap - EXIT
}

install_kubectl() {
  if [ "$(installed_kubectl_version || true)" = "v${KUBECTL_VERSION}" ]; then
    echo "kubectl already installed at pinned version v${KUBECTL_VERSION} — skipping"
    return 0
  fi
  local platform
  case "$HOST_OS" in
    linux)  platform="linux" ;;
    macos)  platform="darwin" ;;
    *)      echo "install-as-root.sh: unsupported HOST_OS '$HOST_OS'" >&2; exit 1 ;;
  esac
  local arch_path="${platform}/${HOST_ARCH}"
  tmpdir="$(mktemp -d)"
  trap 'rm -rf "$tmpdir"' EXIT
  echo "installing kubectl v${KUBECTL_VERSION} (${arch_path}) ..."
  curl -fsSL -o "$tmpdir/kubectl" \
    "https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/${arch_path}/kubectl"
  # Verify against the published checksum sidecar (the per-arch published
  # file, not hardcoded) — same source of truth for every arch.
  local expected_sha
  expected_sha="$(curl -fsSL "https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/${arch_path}/kubectl.sha256" \
    | tr -d '[:space:]')"
  local actual_sha
  actual_sha="$(sha256_of "$tmpdir/kubectl")"
  if [ "$actual_sha" != "$expected_sha" ]; then
    echo "ERROR: sha256 mismatch for kubectl v${KUBECTL_VERSION}" >&2
    echo "  expected: ${expected_sha}" >&2
    echo "  actual:   ${actual_sha}" >&2
    return 1
  fi
  chmod +x "$tmpdir/kubectl"
  if [ "$HOST_OS" = "macos" ]; then
    # Keep the pinned binary next to the other Homebrew-installed tools.
    local target="$(brew --prefix)/bin/kubectl"
    install -m 0755 "$tmpdir/kubectl" "$target"
    echo "kubectl installed at: ${target}"
  else
    install -m 0755 "$tmpdir/kubectl" /usr/local/bin/kubectl
    echo "kubectl installed at: /usr/local/bin/kubectl"
  fi
  rm -rf "$tmpdir"
  trap - EXIT
}

if [ "$HOST_OS" = "macos" ]; then
  # ------- macOS: Homebrew, regular user, no root -------
  if ! command -v brew >/dev/null 2>&1; then
    cat >&2 <<'MSG'
Homebrew not found — install it first:
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  # Apple Silicon:    /opt/homebrew/bin is on PATH afterwards automatically
  # Intel:            /usr/local/bin (add it to your PATH if your shell doesn't)
MSG
    echo "then re-run:  bash scripts/install-as-root.sh" >&2
    exit 1
  fi

  # Xcode Command Line Tools are required for native gem builds (ffi,
  # openssl, and serverspec's transitive deps compile C extensions).
  if ! xcode-select -p >/dev/null 2>&1; then
    echo "Xcode Command Line Tools required — install them with:" >&2
    echo "  xcode-select --install" >&2
    exit 1
  fi

  echo "Installing host toolchain via Homebrew ($(uname -srm)) ..."
  # qemu:            qemu-system-x86_64 + qemu-img
  # cdrtools:        mkisofs — the iso9660 backing for cloud-localds
  # ansible:         playbook engine
  # ruby:            serverspec stack (compiled gems need the CLT)
  # unzip:           the pinned terraform release archive
  # curl:            downloading (present by default on newer macOS, pinned
  #                  anyway so the version of the installer is reproducible)
  brew install qemu cdrtools ansible ruby unzip curl

  # bundler: brew ruby ships it as a default gem, but install explicitly so
  # the installer is self-sufficient even on fresh ruby versions / brew bottles.
  gem install bundler --no-document || true

  # cloud-localds — the classic cloud image tool; no Homebrew formula exists,
  # so install the pinned upstream script patched to call mkisofs (cdrtools)
  # instead of genisoimage, which does not exist on macOS.
  local_brew_prefix="$(brew --prefix)"
  tmpdir="$(mktemp -d)"
  trap 'rm -rf "$tmpdir"' EXIT
  curl -fsSL -o "$tmpdir/cloud-localds" \
    "https://raw.githubusercontent.com/canonical/cloud-utils/ubuntu/0.32-22-g45fe84a5-0ubuntu1/bin/cloud-localds"
  sed 's/genisoimage/mkisofs/g' "$tmpdir/cloud-localds" > "$local_brew_prefix/bin/cloud-localds"
  chmod +x "$local_brew_prefix/bin/cloud-localds"
  rm -rf "$tmpdir"
  trap - EXIT
  echo "cloud-localds installed at: ${local_brew_prefix}/bin/cloud-localds"

  install_terraform
  install_kubectl

else
  # ------- Linux: apt via sudo (must run as root) -------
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

  install_terraform
  install_kubectl
fi

# Sanity check
if [ "$HOST_OS" = "macos" ]; then
  if [ -f /etc/os-release ]; then
    . /etc/os-release
    echo "distro: ${PRETTY_NAME:-$NAME $VERSION}"
  else
    echo "host: $(uname -srm)"
  fi
elif [ -r /etc/os-release ]; then
  . /etc/os-release
  echo "distro: ${PRETTY_NAME:-$NAME $VERSION}"
fi
echo "--- tool check ---"
missing=0
for cmd in qemu-system-x86_64 qemu-img cloud-localds ansible-playbook ruby bundle git ssh terraform kubectl; do
  if command -v "$cmd" >/dev/null 2>&1; then echo "  ok   $cmd"; else echo "  MISSING: $cmd"; missing=1; fi
done
if [ "$missing" -ne 0 ]; then
  echo >&2
  if [ "$HOST_OS" = "macos" ]; then
    echo "one or more tools are missing — check your PATH (brew bin: $(brew --prefix)/bin)" >&2
  else
    echo "one or more tools are missing — re-run this installer" >&2
  fi
  exit 1
fi

echo "--- versions ---"
qemu-system-x86_64 --version | head -1
ansible-playbook --version | head -1
ruby --version
(bundle --version 2>/dev/null || gem list bundler -d 2>/dev/null | head -1)
terraform version | head -1
kubectl version --client 2>/dev/null | head -1

if [ "$HOST_OS" = "macos" ]; then
  echo
  echo "next steps:"
  echo "  - Xcode CLT is required for the native gems (gem install / bundle install);"
  echo "    if a shell can't find brew's binaries, add $(brew --prefix)/bin to PATH"
  echo "  - run 'make deps' (bundle install) as your user before 'make check'"
  echo "  - VMs run under TCG emulation on macOS — they will be slow"
fi
