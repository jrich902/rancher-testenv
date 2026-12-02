#!/bin/bash
# Generate the cloud-init seed ISO for one VM.
# Usage: generate-seed.sh <name> <hostname> <cluster-ip> <cluster-mac> <mgmt-mac> [variant]
#   <name>         internal key: server|agent|nexus
#   <hostname>     hostname cloud-init should set
#   <cluster-ip>   static IP on the shared cluster NIC
#   <cluster-mac>  MAC of the cluster NIC
#   <mgmt-mac>     MAC of the mgmt (slirp) NIC
#   <variant>      server|agent|nexus (default: cluster). The nexus variant
#                  additionally installs docker.io and a pinned
#                  sonatype/nexus3 container (named volume, port 8081).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

NAME="$1"; HOSTNAME="$2"; CLUSTER_IP="$3"; CLUSTER_MAC="$4"; MGMT_MAC="$5"
VARIANT="${6:-cluster}"

SEED_DIR="$SEEDS_DIR"
OUT_ISO="$SEED_DIR/${NAME}-seed.iso"
mkdir -p "$SEED_DIR"

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

# Public SSH key injected into cloud-init.
PUBKEY="$(cat "$HOST_SSH_KEY_PUB")"

# runcmd entries (cloud-init runs each on first boot, in order).
# The boot stalls before sshd comes up if systemd-networkd-wait-online keeps
# waiting for network-online.target after cloud-init has already applied the
# real config, so disable it (network comes up from the network stage above).
RUNCMD=(
  "systemctl disable systemd-networkd-wait-online"
)

if [ "$VARIANT" = "nexus" ]; then
  # Nexus: install docker.io and run the pinned Nexus container. The named
  # nexus-data volume persists repository state across boots; the container
  # is re-created on every cloud-init run (docker rm -f makes it idempotent)
  # and restarts automatically via --restart=always.
  # Pin the image by digest (multi-arch manifest digest, amd64 live proof
  # first). To bump Nexus, bump the tag and the digest together.
  NEXUS_IMAGE="sonatype/nexus3:3.98.3@sha256:29abd49cd52d9984b452a0ddf02d61ea3f36504886ee851b2fecfbbed6bde03d"
  RUNCMD+=(
    "apt-get update"
    "DEBIAN_FRONTEND=noninteractive apt-get install -y curl jq docker.io"
    "systemctl enable docker"
    "docker rm -f nexus 2>/dev/null || true"
    "docker pull ${NEXUS_IMAGE}"
    "docker run -d --name nexus --restart=always -p 8081:8081 -v nexus-data:/nexus-data -e NEXUS_DATA=/nexus-data -e NEXUS_SECURITY_RANDOMPASSWORD=false -e NEXUS_SECURITY_INITIAL_PASSWORD=${NEXUS_ADMIN_PASSWORD} -e INSTALL4J_ADD_VM_PARAMS=\"-Djava.util.prefs.userRoot=/nexus-data/javaprefs -Xms1g -Xmx2g\" ${NEXUS_IMAGE}"
    "bash /root/nexus-bootstrap.sh"
  )
  # Cloud-init write_files entry that drops the bootstrap script onto the
  # guest. It proxies docker.io through the docker proxy and the pinned RKE2
  # tarball through the raw proxy (see inventory/group_vars/all.yml and
  # templates/registries.yaml).
  # Substitution table — __NAME__ placeholders in the heredoc are replaced
  # with the shared constants (scripts/common.sh) before embedding, so the
  # script stays self-contained and the seed is self-describing.
  BOOTSTRAP_SCRIPT="$(cat <<'BOOTSTRAP_EOF'
#!/bin/bash
# Nexus repository bootstrap for the cluster pulls (see terraform/README.md
# and templates/registries.yaml). Idempotent across boots; safe to re-run.
set -euo pipefail

NEXUS_URL="http://127.0.0.1:8081"
AUTH="admin:__NEXUS_ADMIN_PASSWORD__"
# Exported so the retry helper can pass them to a child bash -c shell.
export NEXUS_URL AUTH

echo "waiting for the Nexus API (up to 10 min) ..."
ready=0
for i in $(seq 1 120); do
  # Unauthenticated health probe: the status endpoint needs no auth, so it
  # doesn't consume the admin rate-limit budget and returns 200 as soon as
  # the API can serve read requests.
  if curl -fsS -m 5 "$NEXUS_URL/service/rest/v1/status" >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 5
done
if [ "$ready" -ne 1 ]; then
  echo "ERROR: Nexus API never became ready" >&2
  exit 1
fi
echo "Nexus API is up; enabling anonymous access and the Bearer Token realm, then accepting the EULA"

# Anonymous access must be enabled for containerd/pull clients that connect
# unauthenticated (the RKE2 playbooks pull containerd images and the raw
# tarball proxy with no credentials). Without it, every proxy repository
# answers 401 Unauthorized to unauthenticated requests.
#
# NB: the realm name is the local authorizing realm (NexusAuthorizingRealm);
# do not change the anonymous user's realm.
#
# Both PUTs below go through retry_get/put_with_retry: a fresh Nexus can
# rate-limit (HTTP 429) the admin user for a minute or so, and the callers
# (kubectl/containerd pulls) are not retry-aware enough to absorb that.
retry_put() {
  local desc="$1" url="$2" data="$3" status=""
  for attempt in 1 2 3 4 5 6; do
    status=$(curl -s -m 30 -u "$AUTH" -H "Content-Type: application/json" -X PUT \
      -d "$data" -o /dev/null -w "%{http_code}" "$url") || true
    if [ "$status" = "200" ] || [ "$status" = "204" ]; then
      echo "${desc} (HTTP ${status})"
      return 0
    fi
    echo "${desc}: HTTP ${status} (attempt ${attempt}/6); retrying in 20s ..."
    sleep 20
  done
  echo "ERROR: ${desc} failed after 6 attempts (last HTTP ${status})" >&2
  return 1
}

retry_admin() {
  local desc="$1"; shift
  for attempt in 1 2 3 4 5 6; do
    if "$@"; then
      return 0
    fi
    echo "${desc}: attempt ${attempt}/6 failed; retrying in 20s ..."
    sleep 20
  done
  echo "ERROR: ${desc} failed after 6 attempts" >&2
  return 1
}

retry_put "anonymous access enabled" \
  "$NEXUS_URL/service/rest/v1/security/anonymous" \
  '{"enabled":true,"userId":"anonymous","realmName":"NexusAuthorizingRealm"}'

# Docker pulls through the docker-proxy repository additionally need the
# Docker Bearer Token Realm active (this is what serves the Docker v2 API
# token endpoint). Keep the default auth realm in the list; the anonymous
# realm needs no per-repository grants, since the containerd pulls rely on
# the global anonymous access above.
retry_put "realms activated" \
  "$NEXUS_URL/service/rest/v1/security/realms/active" \
  '["NexusAuthenticatingRealm","DockerToken"]'

# EULA must be accepted before any content flows (downloads/uploads).
# Nexus demands the exact disclaimer text back with accepted flipped to
# true (sending only {"accepted": true} fails with a 500). jq is installed
# by the bootstrap runcmd above. Wrapped in retry_admin because the admin
# user can be rate-limited (HTTP 429) by a fresh Nexus right after boot.
retry_admin "EULA accepted" bash -c '
  set -euo pipefail
  curl -fsS -m 15 -u "$AUTH" "$NEXUS_URL/service/rest/v1/system/eula" | jq .accepted=true \
    | curl -fsS -m 30 -u "$AUTH" -H "Content-Type: application/json" -X POST -d @- \
      "$NEXUS_URL/service/rest/v1/system/eula" -o /dev/null'
echo "EULA accepted"

# Repositories. docker-proxy is the containerd mirror (see templates/
# registries.yaml); rke2-tarball-proxy serves the pinned RKE2 tarball to
# the cluster (see inventory/group_vars/all.yml: rke2_install_tarball_url).
repo_exists() {
  curl -fsS -m 5 -u "$AUTH" "$NEXUS_URL/service/rest/v1/repositories/$1" >/dev/null 2>&1
}

create_docker_proxy() {
  local name="__DOCKER_PROXY_REPO_NAME__"
  if repo_exists "$name"; then
    echo "repository exists: ${name}"
    return 0
  fi
  curl -fsS -m 30 -u "$AUTH" -H "Content-Type: application/json" -H "Accept: application/json" \
    -X POST -d '{"name":"__DOCKER_PROXY_REPO_NAME__","online":true,"storage":{"blobStoreName":"default","strictContentTypeValidation":false},"docker":{"forceBasicAuth":false,"v1Enabled":false},"dockerProxy":{"indexType":"HUB"},"proxy":{"remoteUrl":"https://registry-1.docker.io","contentMaxAge":60,"metadataMaxAge":60},"negativeCache":{"enabled":false,"timeToLive":1},"httpClient":{}}' \
    "$NEXUS_URL/service/rest/v1/repositories/docker/proxy" >/dev/null || return 1
  echo "created repository: ${name}"
}

create_raw_proxy() {
  local name="__RAW_PROXY_REPO_NAME__"
  if repo_exists "$name"; then
    echo "repository exists: ${name}"
    return 0
  fi
  curl -fsS -m 30 -u "$AUTH" -H "Content-Type: application/json" -H "Accept: application/json" \
    -X POST -d '{"name":"__RAW_PROXY_REPO_NAME__","online":true,"storage":{"blobStoreName":"default","strictContentTypeValidation":false},"proxy":{"remoteUrl":"__RAW_PROXY_REMOTE_URL__","contentMaxAge":60,"metadataMaxAge":60},"negativeCache":{"enabled":false,"timeToLive":1},"httpClient":{},"raw":{"contentDisposition":"INLINE"}}' \
    "$NEXUS_URL/service/rest/v1/repositories/raw/proxy" >/dev/null || return 1
  echo "created repository: ${name}"
}

retry_admin "docker-proxy repository created" create_docker_proxy
retry_admin "rke2-tarball-proxy repository created" create_raw_proxy

echo "Nexus bootstrap complete."
BOOTSTRAP_EOF
)"

  BOOTSTRAP_SCRIPT="${BOOTSTRAP_SCRIPT//__NEXUS_ADMIN_PASSWORD__/${NEXUS_ADMIN_PASSWORD}}"
  BOOTSTRAP_SCRIPT="${BOOTSTRAP_SCRIPT//__DOCKER_PROXY_REPO_NAME__/${DOCKER_PROXY_REPO_NAME}}"
  BOOTSTRAP_SCRIPT="${BOOTSTRAP_SCRIPT//__RAW_PROXY_REPO_NAME__/${RAW_PROXY_REPO_NAME}}"
  BOOTSTRAP_SCRIPT="${BOOTSTRAP_SCRIPT//__RAW_PROXY_REMOTE_URL__/${RAW_PROXY_REMOTE_URL}}"
  # Indent the embedded script so the YAML block scalar reads cleanly.
  BOOTSTRAP_SCRIPT="$(echo "$BOOTSTRAP_SCRIPT" | sed 's/^/      /')"
fi

# user-data: plain cloud-config (schema-validated against cloud-config v1).
# The nexus variant also drops the bootstrap script into /root via
# write_files (runs as root at boot, then the runcmd entry executes it).
cat > "$WORKDIR/user-data.yaml" << YAML
#cloud-config
hostname: ${HOSTNAME}
manage_etc_hosts: true
ssh_pwauth: false
$( { [[ "$VARIANT" == "nexus" ]] && cat <<WRITE_FILES_EOF
write_files:
  - path: /root/nexus-bootstrap.sh
    owner: root:root
    permissions: "0755"
    content: |
${BOOTSTRAP_SCRIPT}
WRITE_FILES_EOF
 } || true)
chpasswd:
  expire: false
  users:
    - name: ${DEFAULT_USER}
      password: ${DEFAULT_USER}
users:
  - name: ${DEFAULT_USER}
    gecos: ${USER_GECOS}
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    ssh_authorized_keys:
      - "${PUBKEY}"
runcmd:
$(for entry in "${RUNCMD[@]}"; do echo "  - ${entry}"; done)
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
