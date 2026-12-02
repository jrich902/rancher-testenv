# Rancher RKE2 on QEMU

A local 2-node Kubernetes cluster (one `rke2-server` + one `rke2-agent`)
built from scratch on a plain cloud VM image, **backed by a third VM
running Nexus 3** as the shared repository manager. Container images and the
pinned RKE2 tarball both flow through Nexus; containerd pulls come from a
docker proxy, and the tarball from a raw proxy. No hypervisor management, no
cloud — just headless QEMU and a pinned copy of the unofficial Ansible
playbook.

Two distro variants are available, selected with `DISTRO=`:

- `DISTRO=ubuntu` (the default) — **Ubuntu 24.04** cloud image, `ubuntu`
  guest user.
- `DISTRO=debian` — **Debian 12** (bookworm) cloud image, `debian` guest
  user.

The base image, guest user, gecos, seed, disks, inventory `ansible_user`,
SSH user, playbook and Terraform plan all change together under the same
`make <target> DISTRO=<variant>` invocation — see `scripts/common.sh`.

To make one the persistent default — so you don't have to pass
`DISTRO=` on every command — copy `.env.example` to `.env` and edit it
(repository root, gitignored):

```bash
cp .env.example .env   # then set DISTRO=debian (or ubuntu)
```

Resolution order everywhere: environment / explicit make command line (wins)
> `.env` (repo root) > built-in default (`ubuntu`). Every script in this
lab inherits it, including direct invocation of the scripts.

Everything lives in this repository directory. No cluster state is kept
elsewhere, and no state persists between teardowns.

### Host OS support

The host-side toolchain (QEMU, Ansible, Ruby/Bundler, Terraform, cloud-localds,
kubectl)
is picked from the host OS. `scripts/common.sh` detects it from the `HOST_OS`
environment variable (or `OS`, falling back to `uname -s`) — override
explicitly with `HOST_OS=linux` or `HOST_OS=macos`:

- **Linux** — the original path. Host tooling from the distro archive
  (apt), run as root via `sudo bash scripts/install-as-root.sh`.
- **macOS** — everything via Homebrew, run as your regular user (no sudo):
  `bash scripts/install-as-root.sh`. The installer installs `qemu`,
  `cdrtools` (mkisofs — the iso9660 backing `cloud-localds` needs),
  `ansible`, `ruby`, `unzip`, `curl`, a Homebrew-managed `cloud-localds`
  shim (patched to call mkisofs), and the pinned Terraform and kubectl
  binaries for the host's architecture.

> **Honest state of the macOS path.** Verified via a simulated Homebrew
> environment (stub `brew`/`xcode-select`): installer dispatch, sanity
> checks, and launch warnings all behave as documented, and `bash -n` passes
> on every script. **No boot has been performed on real Apple Silicon
> hardware** — the full lifecycle (`make download-base`, `make seed`,
> `make disks`, `make vm-start`, `make converge`) on macOS is still the
> unverified step. Expect the first real boot to surface small issues, and
> expect it to be slow by design — see the TCG caveats below. The Linux path
> is verified end-to-end, including a live cluster.

Guest-side apt inside the QEMU VMs is unchanged in both cases. Every script
sources `scripts/common.sh`, which exports `HOST_OS` and `HOST_ARCH` and
exposes portable `sha512_of` / `sha256_of` / `stat_bytes` / `df_avail_gb`
helpers for anything that reads the host filesystem.

---

## What this is and what it is not

This repo is a **self-contained, reproducible local lab**. It boots three
headless QEMU VMs from a cloud-image base, provisions two of them as an RKE2
Kubernetes cluster, and runs a third as a Nexus 3 repository manager that the
cluster pulls artifacts from. Nothing is applied to a shared cloud; the
`terraform/` directory documents the production OpenStack shape as a mock
(validateable, never applied locally).

What it is **not**:

- **Not a Helm chart / operator / GitOps setup** — the cluster is provisioned
  imperatively by an Ansible playbook (`rke2-ansible/`).
- **Not a persistent cluster** — `make vm-teardown` wipes everything except the
  base image; state lives in `vm/`, `logs/`, `.run/`, and the Nexus VM's
  `nexus-data` volume.
- **Not a multi-host production platform** — it is 3 VMs on a laptop/VM with a
  multicast netdev segment as a stand-in for a datacenter VLAN.

---

## Architecture

![Architecture](docs/architecture.svg)

> Generated from `docs/architecture.puml` via PlantUML (Docker CLI) —
> regenerate with `make diagram`.

- **Cluster NIC** — a static L2 segment shared by all three VMs via a
  QEMU multicast socket netdev (`mcast=230.0.0.1:9001,localaddr=127.0.0.1`).
  Every host in the segment is reachable L2, so the server's containerd
  pulls and the tarball download both traverse it.
- **Management NIC** — a per-VM slirp user-netdev with a host port
  forward. SSH into each VM from the host via `127.0.0.1:10022` (server) /
  `127.0.0.1:10023` (agent) / `127.0.0.1:10024` (nexus). Also gives the VMs
  outbound internet access for the Nexus bootstrap (docker pull + repo
  setup) at first boot.
- **Management vs cluster** — keep data-plane traffic (Kubernetes) on
  the cluster NIC, and keep SSH/Ansible on the mgmt NIC. This is why the
  inventory points at `127.0.0.1` with a host port, not the cluster IPs.
- **Nexus 3 VM** — a third VM running `sonatype/nexus3:3.98.3` (pinned
  by digest). The cluster pulls its container images through a
  `docker-proxy` repository and the pinned RKE2 tarball through a
  `rke2-tarball-proxy` raw repository — both created idempotently at boot
  by the nexus VM's cloud-init bootstrap script. Nexus serves HTTP on 8081
  inside the VM.

## How a boot works

Everything below is driven by the Makefile; the order matters.

1. **One-time host install** — `make install-root`
   (`scripts/install-as-root.sh`). The installer dispatches on the host OS:
   - **Linux** — run as root (sudo, interactive password); installs the
     root toolchain from the distro archive (qemu-system-x86, qemu-utils,
     cloud-image-utils, ansible, ruby-full, bundler, build-essential,
     libssl-dev, curl, unzip) plus the pinned Terraform and kubectl
     releases (sha256-verified against the published checksums, v1.31.0).
   - **macOS** — run as your regular user (no sudo); installs the same
     toolchain via Homebrew (qemu, cdrtools, ansible, ruby, unzip, curl plus
     a Homebrew-managed cloud-localds shim) and the same pinned Terraform
     and kubectl releases for the host's architecture.
   This is the only step that needs extra privileges.
2. **Preflight** — `make preflight` (`scripts/preflight.sh`). Checks host
   tools (qemu-system-x86_64, qemu-img, cloud-localds, ansible-playbook,
   ruby, bundle, ssh), `/dev/kvm` writability (warn, not fail), the SSH key
   pair, the base image, that ports 10022/10023/10024/9001 are free, and
   that at least 12 GB of disk is free. Exits non-zero on the first hard
   failure.
3. **Base image fetch + per-VM bootstrap** — `make download-base` fetches
   and checksum-verifies the distro base image (idempotent; also implied
   by `disks`), then `make vm-bootstrap` = `make inventory` + `make seed`
   + `make disks`. This is the one command that makes the VMs launchable;
   each step is idempotent:
   - **inventory** (`scripts/gen-inventory.sh`) — regenerates
     `inventory/hosts.yml` (the Ansible inventory, pointing at `127.0.0.1`
     with host ports 10022/10023) and `inventory/group_vars/*.yml`
     (pinned RKE2 version, Calico CNI, Nexus-proxied tarball URL, containerd
     registry-config path, Calico node-IP override, advertise/node-ip pins).
   - **seed** (`scripts/generate-seed.sh`) — builds the three per-VM
     cloud-init seed ISOs under `vm/seeds/`. The nexus variant additionally
     installs docker.io, pulls the pinned Nexus image, launches the pinned
     nexus container, and drops an idempotent bootstrap script onto the
     guest that creates the two repositories.
   - **disks** (`scripts/create-disks.sh`) — creates the three
     `vm/disks/*.qcow2` overlay disks (16 GB per cluster VM, 20 GB for
     nexus) backed by the shared base image.
4. **Launch** — `make vm-start` (`scripts/vm-start.sh`). Daemonizes three
   QEMU processes — **nexus first**, then server, then agent — because
   the cluster must not boot its containerd/images without a reachable
   mirror. Duplicate launches are no-ops (pidfile check).
5. **Provision** — `make converge` (`rke2-ansible/` site.yml). The vendored
   unofficial Ansible playbook installs the pinned RKE2 tarball
   (downloaded **through the Nexus raw proxy**) onto the cluster and
   deploys the registry mirror (**through the Nexus docker proxy** via
   `/etc/rancher/rke2/registries.yaml`). After the playbook,
   `make kubectl-setup` re-asserts kubectl access; `make kubectl-host`
   gives your local machine its own kubeconfig snapshot (see the kubectl
   section below).
6. **Verify state** — `make check` (serverspec) and `make verify`
   (kubectl node list from the server VM). Then use `make tmux-lab` to
   open the lab tab: ssh panes for the cluster nodes + a live console
   pane streaming the check output.
7. **Operate** — `make vm-status` (pidfile + port state), `make vm-stop`
   (cluster down first, then nexus; SIGTERM 60s → SIGKILL), and
   `make vm-teardown` when done (wipes disks/seeds/logs/inventory; keeps
   the base image; `-wipe-base` removes it too).

The rest of this README walks through the moving parts.

---

## Network layout

| VM          | Cluster NIC (static) | Mgmt NIC (slirp) | Host forward |
|-------------|----------------------|------------------|--------------|
| rke2-server | 192.168.123.10/24 (`52:54:00:aa:bb:10`) | DHCP            | `127.0.0.1:10022 → 22` |
| rke2-agent  | 192.168.123.11/24 (`52:54:00:aa:bb:11`) | DHCP            | `127.0.0.1:10023 → 22` |
| nexus       | 192.168.123.20/24 (`52:54:00:aa:bb:20`) | DHCP            | `127.0.0.1:10024 → 22` |

- Cluster subnet: `192.168.123.0/24` (static, no gateway needed — the
  three VMs are the only hosts).
- The shared cluster segment is a **multicast socket netdev**:
  `-netdev socket,id=cluster,mcast=230.0.0.1:9001,localaddr=127.0.0.1`
  (see `scripts/common.sh`). Every host in the segment shares the same
  L2 broadcast domain, so the cluster can pull artifacts from Nexus over
  the segment, and Nexus is reachable from both cluster VMs.
- QEMU's socket netdev with `mcast=` binds the address and needs no root
  routing (loopback delivery via `localaddr=127.0.0.1`). See the
  design-decisions section for why multicast was chosen over the old
  listen/connect socket.
- `make preflight` checks that the multicast port and the three SSH
  forwards are free before the VMs are launched.

### Request flows

Two request flows traverse the segment. Both are served by Nexus and both
are what the cluster itself consumes:

```
containerd (server + agent)                      rke2-ansible converge
   │                                                │
   │  pull images via containerd mirror             │  download tarball via raw proxy
   ▼                                                ▼
http://192.168.123.20:8081/repository/docker-proxy/<img>
                                                   http://192.168.123.20:8081/repository/rke2-tarball-proxy/rke2.linux-amd64.tar.gz
   │                                                                   │
   └─────────▶ nexus-vm (192.168.123.20) — Nexus 3.98.3, HTTP :8081 ─────┘
```

- **Containerd pulls** — the kubelet's containerd resolves `docker.io`
  through the repo-local mirror in `templates/registries.yaml`, which the
  vendored playbook deploys to `/etc/rancher/rke2/registries.yaml`
  (`rke2_registry_config_file_path`). The endpoint is the **bare
  repository base URL**, no `/v2/` suffix — containerd appends `/v2`
  automatically. The default `https://index.docker.io/v2` is still tried
  as a last resort (set `mirror_then_default` via the containerd config
  if air-gapped pulls should be enforced).
- **RKE2 tarball** — `rke2_install_tarball_url` in
  `inventory/group_vars/all.yml` points the playbook's tarball step at
  `http://192.168.123.20:8081/repository/rke2-tarball-proxy/rke2.linux-amd64.tar.gz`.
  The playbook's `get_url` step then downloads through the proxy instead
  of GitHub directly.

---

## Sizing

| resource | value |
|----------|-------|
| vCPUs    | 2 per VM (host: 8 cores) |
| RAM      | 4 GB per VM (host: 60 GB) |
| Disk     | 16 GB qcow2 per cluster VM (backed by a shared base image); Nexus VM: 20 GB qcow2 |
| CPU      | `host` (KVM) with `x86-64-v2` fallback — the default qemu64 model does not advertise SSE4.2/POPCNT, which the RKE2/Calico/CoreDNS images need |

On macOS there is no KVM device: VMs run under TCG software emulation
(`-cpu x86-64-v2`), which is a large slowdown for the first boot and
steady-state. That is expected and the images are the same either way.
| RKE2     | `v1.36.6+rke2r2` (pinned) |
| Nexus    | `sonatype/nexus3:3.98.3` (pinned by digest, amd64) |
| Image    | Ubuntu 24.04: `ubuntu-24.04-server-cloudimg-amd64.img` (~592 MB) · Debian 12: `debian-12-generic-amd64.qcow2` (~417 MB) — both selected by `DISTRO` |

The sizing values live in `scripts/common.sh` (`VM_CPUS`, `VM_MEMORY`,
`VM_DISK_SIZE`, `VM_CPU`, `NEXUS_VM_CPUS`, `NEXUS_VM_MEMORY`,
`NEXUS_VM_DISK_SIZE`). Edit them and re-run `make disks` + `make vm-start`.

---

## The Nexus VM

Nexus is a first-class, always-on VM — not a sidecar. It is built from the
same base image with its own seed, disk, and sizing, and it serves the
cluster's artifact traffic.

- **Image pin** — `sonatype/nexus3:3.98.3@sha256:29abd49cd52d9984b452a0ddf02d61ea3f36504886ee851b2fecfbbed6bde03d`
  (multi-arch manifest digest, amd64 live proof first). To bump Nexus, bump
  the tag and the digest **together** — the two are embedded in the seed
  in one edit.
- **Persistence** — a named `nexus-data` volume (`-v nexus-data:/nexus-data`)
  holds repository state and Nexus's own metadata. The container is
  recreated idempotently at each boot (`docker rm -f` + `docker run`) with
  `--restart=always`, and `NEXUS_DATA=/nexus-data` keeps the runtime data
  dir inside the volume.
- **Container flags** —
  - `NEXUS_SECURITY_RANDOMPASSWORD=false` — the admin password is set
    explicitly, not randomized.
  - `NEXUS_SECURITY_INITIAL_PASSWORD=${NEXUS_ADMIN_PASSWORD}` (`admin123`
    by default).
  - `INSTALL4J_ADD_VM_PARAMS="-Djava.util.prefs.userRoot=/nexus-data/javaprefs -Xms1g -Xmx2g"` —
    writes the Java preferences store under the volume (not under the
    writable container layer) so EULA acceptance and repo state survive
    container recreation, plus a 1 GB floor / 2 GB ceiling.
- **Boot order** — nexus must be up before the server boots: `make vm-start`
  launches it first (and `make vm-stop` stops the cluster first).

### The cloud-init bootstrap script

The nexus-variant seed drops `/root/nexus-bootstrap.sh` onto the guest via a
`write_files` entry (runs as root at first boot) and executes it from the
`runcmd`. It is **idempotent across boots** and safe to re-run. It:

1. Waits for the Nexus API (up to 10 min, 5 s poll interval) — unauthenticated
   `status` probe (`/service/rest/v1/status`), which needs no auth.
2. **Enables anonymous access** (`PUT /service/rest/v1/security/anonymous`,
   `{"enabled":true,"userId":"anonymous","realmName":"NexusAuthorizingRealm"}`)
   and puts the Docker Bearer Token Realm into the active-realms list
   (`PUT /service/rest/v1/security/realms/active` with
   `["NexusAuthenticatingRealm","DockerToken"]`). Both are retry-wrapped
   (6 attempts, 20 s backoff) because a fresh Nexus can rate-limit the admin
   user (HTTP 429) for up to a minute. Without this the unauthenticated
   `docker-proxy`/`rke2-tarball-proxy` endpoints answer 401 to containerd and
   the `kubectl`/playbook pulls — anonymous access is the principled fix the
   Nexus docs prescribe for that path.
3. **Accepts the EULA** before any content flows. Nexus 3.98 requires the
   exact disclaimer text back with `accepted` flipped to `true`; the
   bootstrap does `jq '.accepted = true'` over the current document so the
   disclaimer text stays byte-identical. (Sending only `{"accepted": true}`
   fails with a 500.)
4. **Creates two repositories** (skipped if they already exist):
   - `docker-proxy` — a docker-proxy repository fronting
     `https://registry-1.docker.io`. The payload includes
     `"docker":{"forceBasicAuth":false,"v1Enabled":false}` and
     `"dockerProxy":{"indexType":"HUB"}`.
   - `rke2-tarball-proxy` — a raw-proxy repository with
     `"raw":{"contentDisposition":"INLINE"}`, fronting the pinned GitHub
     release URL in `scripts/common.sh` (`RAW_PROXY_REMOTE_URL`). This is
     what serves the RKE2 tarball to the playbook.

The cloud-init `user-data` for the nexus variant also includes (in order):
`systemctl disable systemd-networkd-wait-online`, `apt-get update`,
`apt-get install -y curl jq docker.io`, `systemctl enable docker`,
`docker rm -f nexus` (idempotent), `docker pull <pinned image>`,
`docker run ...` (the pinned container), then the bootstrap script.

### Seeds are reproducible from constants

`scripts/generate-seed.sh` is templated: `__NAME__` placeholders in the
bootstrap heredoc are swapped for the shared constants from
`scripts/common.sh` (`NEXUS_ADMIN_PASSWORD`, `DOCKER_PROXY_REPO_NAME`,
`RAW_PROXY_REPO_NAME`, `RAW_PROXY_REMOTE_URL`) before embedding, so the
seed, the inventory and the checks agree **by construction** — the same
constants flow through `make seed`, `make inventory` and `make check`.

---

## The cloud-init seed

Each VM boots from a per-VM cloud-init seed ISO under `vm/seeds/`. The seed is
built by `cloud-localds` (`scripts/generate-seed.sh`) from two files:

- `user-data.yaml` — cloud-config v1, schema-validated. Sets the hostname,
  `manage_etc_hosts: true`, `ssh_pwauth: false`, the guest user (NOPASSWD
  sudo, `/bin/bash` shell; the password matches the guest user's name —
  `ubuntu` on the Ubuntu variant, `debian` on the Debian variant;
  `DEFAULT_USER`/`USER_GECOS` in `scripts/common.sh`), the host public SSH
  key in `ssh_authorized_keys`, the nexus variant's write_files bootstrap,
  and the `runcmd` entries (see below).
- `network-config.yaml` — a Format v2 netplan document, supplied via cloud-localds'
  `-N` flag (not write_files), so the renderer is honoured at boot. Matches NICs
  by **MAC address** (robust to kernel naming):
  - `cluster-nic` — static `192.168.123.X/24` from the per-VM table above.
  - `mgmt-nic` — `dhcp4: true` on the slirp NAT (no static IP — it only needs
    outbound internet + SSH).

The `runcmd` entries run **once, in order, at first boot**:

1. `systemctl disable systemd-networkd-wait-online` — the cloud image's
   default unit (`systemd-networkd-wait-online`) can outlast the cloud-init
   network stage and stall the boot before sshd comes up if left enabled.
2. (Nexus variant only) `apt-get update`,
   `DEBIAN_FRONTEND=noninteractive apt-get install -y curl jq docker.io`,
   `systemctl enable docker`, `docker rm -f nexus`, `docker pull <pinned
   image>`, `docker run ...`, `bash /root/nexus-bootstrap.sh`.

The cluster-variant seeds (server, agent) skip the docker/container step
entirely — they only carry the `disable systemd-networkd-wait-online` entry.

The cloud-init `user-data` is generated by the seed builder from the shared
constants — the hostname, IPs and MACs all come from `scripts/common.sh`.

---

## The Ansible inventory & playbook

### Why the vendored unofficial playbook?

There is no official Rancher Ansible playbook for RKE2 — Rancher's own
provisioning path is the tarball + `rke2` installer (or a Rancher server
managing the install), which is imperative and self-managed, not an
idempotent, checksum-managed playbook. To keep this lab self-contained and
reproducible, the base provisioning mechanism is the **vendored unofficial
playbook** (`rke2-ansible/` — upstream
[`rancherfederal/rke2-ansible`](https://github.com/rancherfederal/rke2-ansible),
v2.1.0, published by Rancher Government). It exists because it gives:

- an Ansible-native, idempotent install path — config is deployed via
  `add_ansible_managed_config` (checksum-managed, safe to re-run), the pinned
  tarball installs under `/var/lib/rancher/rke2/`, and the manifests
  (`templates/addons/`) are synced from repo-local content;
- a tarball/air-gap install path — `rke2_install_tarball_url` is fetched via
  `get_url`, so the lab routes the tarball through the Nexus raw proxy instead
  of GitHub directly;
- one distro-agnostic role that branches on `os_family` (apt for the Debian
  family), so the Ubuntu 24.04 and Debian 12 variants share it — only the
  entry point differs (`site.yml` vs `site-debian12.yml`);
- a pinned, in-repo baseline — unmodified upstream except for the lint config,
  so `make converge` is reproducible and never fetches upstream at converge
  time.

The trade-off is that it is **unofficial** — Rancher Government publishes it
"as-is", best-effort, with no support guarantee — so it is vendored and pinned
rather than pulled live, and the distro entry points are kept thin on purpose.

### How inventory is generated

`make inventory` (`scripts/gen-inventory.sh`) regenerates
`inventory/hosts.yml` and `inventory/group_vars/{all,rke2_servers,rke2_agents}.yml`.
Everything is derived from the shared constants in `scripts/common.sh`, so
its values cannot drift from the seed or from the VMs.

**`hosts.yml`** — a nested inventory: one `rke2_cluster` parent containing
`rke2_servers` (rke2-server) and `rke2_agents` (rke2-agent), each host with:

- `ansible_host: 127.0.0.1` (the mgmt NIC — SSH arrives via the host port forward)
- `ansible_port: 10022` / `10023` (per-VM host forwards)
- `ansible_user: <guest user>` — `ubuntu` on the Ubuntu variant, `debian` on the
  Debian variant (`DEFAULT_USER` in `scripts/common.sh`)
- `ansible_ssh_private_key_file: ~/.ssh/id_ed25519`
- `ansible_ssh_extra_args: "-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"`

**`group_vars/all.yml`** — the pins, deliberately centralised:

| var | value | why |
|-----|-------|-----|
| `rke2_install_version` | `v1.36.6+rke2r2` | pinned release; the Nexus raw-proxy remote URL must be bumped in the same edit (see `scripts/common.sh` `RAW_PROXY_REMOTE_URL`) |
| `rke2_kubernetes_api_server_host` | `192.168.123.10` | in-cluster join URL points at the static cluster VLAN, not the mgmt NIC |
| `cluster_rke2_config: cni` | `calico` | see CNI section below |
| `rke2_registry_config_file_path` | `{{ playbook_dir }}/../../templates/registries.yaml` | the playbook renders this into `/etc/rancher/rke2/registries.yaml` |
| `rke2_install_tarball_url` | `http://192.168.123.20:8081/repository/rke2-tarball-proxy/rke2.linux-amd64.tar.gz` | the tarball download flows through the Nexus raw proxy — reachability requires the shared cluster segment |

**`group_vars/rke2_servers.yml`** — server-only pins:

- `group_rke2_config: { advertise-address: <server IP>, node-ip: <server IP> }` —
  pins the server's advertised IPs to the static cluster VLAN. Without this,
  rke2 derives node-ip/advertise-address from the default route (the mgmt NIC)
  and agents would dial the mgmt address instead of the cluster one.
- `rke2_manifest_config_directory: "{{ playbook_dir }}/../../templates/addons/"` —
  the first server receives the Calico addon manifests from this directory
  (see CNI section).

**`group_vars/rke2_agents.yml`** — agent-only pin:

- `group_rke2_config: { node-ip: 192.168.123.11 }` — pins the kubelet's
  advertised address to the static cluster VLAN. Without it, the default
  route on the mgmt NIC would leak the DHCP IP into the cluster.

### What the playbook does

The vendored unofficial playbook (`rke2-ansible/`) is the pinned upstream —
not modified from upstream except for lint config. `make converge` runs:

```bash
cd rke2-ansible && ansible-playbook -i <project>/inventory/hosts.yml site.yml -b
# Debian 12 variant: cd rke2-ansible && ansible-playbook -i <project>/inventory/hosts.yml site-debian12.yml -b
```

(`-b` = become root; the cluster is provisioned as root.) Both `site.yml`
and `site-debian12.yml` import the vendored `playbooks/install.yml` —
which applies the `rke2` role — unchanged; the vendored role is
distro-agnostic (it branches on `os_family` and is apt-based for both),
so the only per-distro entry point is this wrapper. The Makefile picks
one or the other from `DISTRO` (see `scripts/common.sh`). The role's
relevant stages:

- **config deploy** — writes `/etc/rancher/rke2/config.yaml`,
  `registries.yaml`, audit-policy, and the systemd env file; each via
  `add_ansible_managed_config` (content checksum-managed, idempotent).
- **tarball install** — `get_url` from `rke2_install_tarball_url` (the Nexus
  raw proxy), extracts, installs, and deploys the binaries under
  `/var/lib/rancher/rke2/`.
- **manifest sync** — copies the `templates/addons/` manifests onto the
  first server (`rke2_manifest_config_directory`), so `rke2-calico` is
  installed from repo-local content.

After the playbook completes, `make converge` chains `scripts/setup-kubectl.sh`
to re-assert kubectl access — and `make kubectl-host` copies the resulting
server-side kubeconfig snapshot to your machine (see the kubectl section).

---

## The Calico pin

The cluster runs **Calico** as its CNI (`cluster_rke2_config: { cni:
calico }` in `inventory/group_vars/all.yml`). RKE2's default is `canal`, but
its `flexvol-driver` init container traps (exit code 132 / SIGILL) right
after start on this QEMU v2.5+ guest, so the canal DaemonSet never becomes
ready and pod networking (and CoreDNS) never comes up. Calico is the
supported alternative; switching is a one-line config change + re-converge.

Calico also needs one deliberate override, applied as a repo-local manifest
(`templates/addons/rke2-calico-config.yaml`), copied onto the first server
by `rke2_manifest_config_directory` (applied on startup and on file change).
The chart default leaves `nodeAddressAutodetectionV4` empty; because the
rke2 cluster sets `global.clusterCIDRv4`, the chart then injects
`firstFound: true`, which scans the whole interface list and picks the
mgmt NIC (the slirp NAT 10.0.2.15/24) first. Calico-node then locks in the
mgmt address and dies with "conflicting node detected: IPv4 address
conflict" (the mgmt NIC is shared by both VMs). The override pins the node
address to the Kubernetes-reported InternalIP:

```yaml
spec:
  valuesContent: |-
    installation:
      calicoNetwork:
        nodeAddressAutodetectionV4:
          kubernetes: NodeInternalIP
```

The manifest is consumed through the documented rke2-calico HelmChartConfig
`valuesContent` mechanism — values are deep-merged over the chart defaults,
so nothing else changes.

---

## Quick start

**Prerequisites.** The VMs are built with QEMU and provisioned with
Ansible. One-time:

```bash
# Linux:          sudo bash scripts/install-as-root.sh
# macOS:          bash scripts/install-as-root.sh   (regular user, no sudo)
```

The Linux path installs the toolchain from the host distro archive
(qemu-system-x86, qemu-utils, cloud-image-utils, ansible, ruby-full,
build-essential, libssl-dev, curl, unzip) plus the pinned Terraform and
kubectl releases (sha256-verified against the published checksums,
v1.31.0); the macOS path installs the same via Homebrew. The two paths
share the same pinned versions and the same sha256 verification against the
published checksums. kubectl is the host-side client — it is for
accessing the cluster from your machine, not for running inside an image.
Once installed, `make kubectl-host` copies the server VM's kubeconfig
snapshot to your machine (see the kubectl section below). You must also have Homebrew (macOS) or a working apt
archive (Linux) and an SSH key at `~/.ssh/id_ed25519`.

Then, as your regular user, verify the host is ready:

```bash
make preflight                # tools, KVM, SSH key, disk space, ports
```

On macOS, `preflight` warns (instead of failing) about the missing KVM
device — VMs fall back to TCG emulation, so they boot and run slower.

One-time base image fetch — idempotent, checksum-verified (the `disks`
target depends on it, so this is also implied):

```bash
make download-base            # fetch + verify the distro base image
```

Build the per-VM artifacts (idempotent). For the Debian 12 variant, add
`DISTRO=debian` (or put it in `.env` as the persistent default) — the
seed, disks, inventory, base image and SSH/guest user all follow it:

```bash
make vm-bootstrap               # inventory + seed + disks — makes the VMs launchable
make vm-bootstrap DISTRO=debian # same, Debian 12 variant
```

Launch the VMs (headless, daemonized). Nexus comes up **first** — the
cluster pulls its artifacts through it, so the Nexus VM must be up and
answering before the server boots:

```bash
make vm-start
```

On macOS there is no KVM: VMs run under TCG software emulation, so first
boots (and steady state) are much slower than on a Linux host with KVM.
That is the expected shape of the lab there; consider running the lab on
a Linux VM (UTM/Lima, cloud VM, or a distro VM) if throughput matters.

Once the VMs are up and answering SSH, run the playbook. The inventory
file is generated from this repo (not the repo's sample), and the
playbook is run from the vendored clone:

```bash
make converge                 # full install (server first, then agent)
# or with extra tags, e.g.
make converge EXTRA_ARGS="--tags cis"
```

The converge pulls the pinned RKE2 tarball **through the Nexus raw proxy**
(`rke2_install_tarball_url` in `inventory/group_vars/all.yml`) and containerd
pulls **through the Nexus docker proxy** (`rke2_registry_config_file_path`
+ `templates/registries.yaml`). Both are served from the shared cluster
segment by the Nexus VM, which is why Nexus is launched before the
server and why it must be reachable from the cluster VMs. The playbook
run is `site.yml` (or `site-debian12.yml` under `DISTRO=debian`) — see the
"The Ansible inventory & playbook" section.

Check state and confirm the cluster is real:

```bash
make check                    # serverspec against nexus + server + agent
make verify                   # kubectl from the server VM (sudo; NOPASSWD on guest)
```

Or open the lab tab — the cluster nodes logged in over ssh, and the
console pane live-streaming a command (default: `make check`, with the
distro selection propagated into the command — e.g. `make check 2>&1
DISTRO=debian` when `DISTRO=debian` is selected):

```bash
make tmux-lab                          # ssh panes + live serverspec output
make tmux-lab DISTRO=debian            # ssh panes + serverspec against debian
make tmux-lab CONSOLE_CMD='make converge 2>&1'
```

**kubectl access:** kubectl works directly in the server VM for the
guest user (`ubuntu` on the Ubuntu variant, `debian` on the Debian
variant). `make converge` chains `scripts/setup-kubectl.sh` (the same script `make kubectl-setup` runs), which makes
the rke2 tree traversable/executable (`/var/lib/rancher`, `rke2`, `data/`
and the version dir are `0755`, the `kubectl` binary is `0755`), symlinks `/usr/local/bin/kubectl`
to the rke2 kubectl, and writes a kubeconfig snapshot to
`~/.kube/config` (mode `600`, owned by the guest user). The stig task in the
rke2-ansible role re-asserts `0750`/`0600` modes on every converge, so
if the playbook was run by hand, re-run `make kubectl-setup` to restore
it (the guest user's access):

```bash
make kubectl-setup    # re-assert kubectl access on the server VM
kubectl get nodes     # from the master pane
```

The kubeconfig snapshot mirrors the server's `/etc/rancher/rke2/rke2.yaml`;
if certs rotate after a server restart the copy goes stale and
`kubectl` may fail to connect — re-run `make kubectl-setup` to refresh
it. The agent pane is intentionally kubectl-less (it is a worker — no
kubeconfig, no apiserver). `make verify` from the host still runs the
authoritative check under `sudo`:

```bash
make verify
```

To use kubectl from your local machine instead of the server VM (pinned
host-side client + the server VM's kubeconfig snapshot), see
"kubectl, from the host" below.

Tear down when done:

```bash
make vm-teardown              # stop VMs + wipe disks/seeds/logs/inventory
```

---

## State checks

`make check` runs the vendored serverspec suite against all three VMs over
SSH. Each spec is a state assertion — it never mutates the guest; it only
asks the question and exits non-zero if it is false.

| spec | node | checks |
|------|------|--------|
| `spec/nexus.rb` | nexus | docker installed + running; pinned named container running; Nexus API listening on 8081; API answers the repo list; raw-proxy tarball fetch returns **200** |
| `spec/server.rb` | rke2-server | rke2-server enabled + running; `/etc/rancher/rke2/rke2.yaml` exists; node-token file exists; `bin/kubectl` exists; port 6443 listening |
| `spec/agent.rb` | rke2-agent | rke2-agent enabled + running; `config.yaml` joins the server at `https://192.168.123.10:9345`; `config.yaml` pins `node-ip: 192.168.123.11` |

The Makefile drives each run with `SERVERSPEC_HOST=127.0.0.1
SERVERSPEC_PORT=<port> SERVERSPEC_KEY=~/.ssh/id_ed25519
[NEXUS_PORT=8081 NEXUS_ADMIN_PASSWORD=admin123]`.

The checks are intentionally thin and deterministic: no fixtures to keep in
sync, no mutable state asserted. They answer "is it provisioned the way we
pinned it?", which is what we want to verify in CI.

---

## kubectl, from the host

There are two kubectl setups, and they are deliberately separate.

**In-VM (the server box):** kubectl usable as the guest user inside the
server VM — the authoritative path. The stig task in the rke2-ansible
role re-asserts `0750`/`0600` modes on the rke2 tree on every converge,
so `scripts/setup-kubectl.sh` runs after every converge (and can be
re-run any time) to make the tree traversable/executable (`/var/lib/rancher`,
`rke2`, `data/` and the version dir are `0755`, the `kubectl` binary is
`0755`), symlink `/usr/local/bin/kubectl` to the rke2 binary, and write a
fresh kubeconfig snapshot to `~/.kube/config` (mode `600`, owned by the
guest user). The snapshot mirrors the server's `/etc/rancher/rke2/rke2.yaml`;
if certs rotate after a long-running server restart, re-run
`make kubectl-setup` to refresh it.

**Host-side (your machine):** a pinned, sha256-verified `kubectl` binary
(v1.31.0) installed by `make install-root` — it is for *you*, on the host,
not for anything running without a shell. On top of the binary,
`make kubectl-host` copies the server VM's kubeconfig snapshot to a
dedicated host-side file — `~/.kube/rancher-testenv` (mode `600`) — so
your main `~/.kube/config` (which may hold another cluster, e.g. minikube)
is never clobbered. That file embeds the CA and client certificates
(`certificate-authority-data` / `client-certificate-data`), so it carries
no host-absolute paths and needs no further edits.

The snapshot points the host at the API inside the VM
(`https://127.0.0.1:6443`), so the host needs a port forward to reach it.
In one terminal:

```bash
ssh -N -L 6443:127.0.0.1:6443 -p 10022 debian@127.0.0.1   # distro-derived port/user
```

then, in another:

```bash
kubectl --kubeconfig ~/.kube/rancher-testenv get nodes -o wide
```

The forward must be running for host kubectl to work. `6443` must be free
on the host (the API binds inside the VM). If kubectl from the host fails
to connect, re-run `make kubectl-setup` (refresh the server snapshot) and
then `make kubectl-host` (refresh the host copy).

Two final notes:

- `make verify` — over SSH with sudo, on the server VM: current
  `kubectl get nodes -o wide` and `kubectl get nodes -L
  kubernetes.io/hostname`. This is the authoritative "is the cluster real"
  check — it never goes through kubeconfig snapshots.
- The agent VM stays kubectl-less by design — it is a worker, not a master.

---

## Folder layout

Every file does one job; nothing is implicit. The layout:

```
.
├── README.md                        — this file
├── Makefile                         — every target: build, boot, check, teardown
├── Gemfile                          — serverspec + openssl (native build)
├── Gemfile.lock                     — locked gems
├── .gitignore                       — ignores vm/, logs/, .run/, vendor/, inventory/, terraform/.terraform/
├── .pre-commit-config.yaml          — ansible-lint gate (only when rke2-ansible/ is touched)
├── .bundle/config                   — BUNDLE_PATH: vendor/bundle (gems live outside the repo tree)
├── spec/                            — serverspec state checks (state-less, no fixtures)
│   ├── nexus.rb                     — docker up, pinned container, API reachable, tarball 200
│   ├── server.rb                    — rke2-server running, kubeconfig, node-token, kubectl, :6443
│   └── agent.rb                     — rke2-agent running, :9345 join URL, node-ip pin
├── spec_helper.rb                   — serverspec ssh backend; host/port/user/key from ENV (user defaults to DEFAULT_USER)
├── scripts/                         — the lifecycle tooling (every make target dispatches here)
│   ├── common.sh                    — the shared constants: IPs, MACs, netdev, sizing, paths, DISTRO switch
│   ├── download-base.sh             — fetch + checksum-verify the distro base image (one-shot, idempotent)
│   ├── generate-seed.sh             — per-VM cloud-init seed builder (nexus variant adds docker + bootstrap)
│   ├── create-disks.sh              — per-VM qcow2 overlay disks (idempotent)
│   ├── gen-inventory.sh             — regenerates inventory/ (hosts.yml + group_vars/)
│   ├── preflight.sh                 — host tool / KVM / SSH key / port / disk-space checks
│   ├── install-as-root.sh           — one-shot root installer (qemu, ansible, ruby, terraform, ...)
│   ├── vm-start.sh                  — launch all three VMs (nexus first), headless, daemonized
│   ├── vm-stop.sh                   — graceful stop (cluster first), SIGTERM 60s then SIGKILL
│   ├── vm-status.sh                 — pidfile + TCP-port state for each VM
│   ├── setup-kubectl.sh             — kubectl access for the guest user (post-converge)
│   ├── setup-kubectl-host.sh        — host-side kubeconfig snapshot for your local machine
│   ├── teardown-vms.sh              — stop + wipe VMs, disks, seeds, logs, inventory (--wipe-base)
│   └── tmux-lab.sh                  — open a tmux tab with ssh panes + a live console pane
├── templates/
│   ├── registries.yaml               — containerd mirror: docker.io → Nexus docker-proxy (bare repo base)
│   └── addons/
│       └── rke2-calico-config.yaml   — Calico HelmChartConfig: pins nodeAddressAutodetectionV4 → NodeInternalIP
├── inventory/                        — GENERATED (git-ignored); regenerate via make inventory
│   ├── hosts.yml                     — rke2_cluster / rke2_servers / rke2_agents (127.0.0.1 + host ports)
│   └── group_vars/
│       ├── all.yml                   — pinned RKE2, Calico CNI, Nexus-proxy URLs, registry-config path
│       ├── rke2_servers.yml         — advertise/node-ip pins + Calico manifest directory
│       └── rke2_agents.yml           — agent node-ip pin
├── rke2-ansible/                     — vendored pinned unofficial playbook (not modified upstream)
│   ├── site.yml                      — Ubuntu variant entry; imports playbooks/install.yml
│   ├── site-debian12.yml             — Debian 12 variant entry; imports playbooks/install.yml (same vendored playbook)
│   ├── playbooks/install.yml         — the entrypoint; applies roles/rke2
│   ├── roles/rke2/                   — the RKE2 install/config role (Ansible internals)
│   └── playbooks/{testing,rotate-certs.yaml,upgrade.yml} + docs/ (upstream)
├── terraform/                        — production-shape mock (OpenStack, never applied locally)
│   ├── versions.tf                   — Terraform >= 1.17.0 + openstack ~> 3.5.0 pin
│   ├── variables.tf                  — inputs (IPs, CIDR, sizing, ports, image/flavor/key-pair)
│   ├── mock-openstack.tf             — the mock: network, subnet, security group, 3 static-IP ports, 3 instances
│   ├── outputs.tf                    — cluster_subnet / rke2_server_ip / rke2_agent_ip / nexus_ip
│   ├── README.md                     — what the mock models and how to validate/apply it
│   └── debian/                       — Debian 12 variant of the same plan (bookworm image help; selected by DISTRO=debian)
├── .run/                             — runtime pidfiles (git-ignored)
├── logs/                             — runtime serial consoles (git-ignored); rke2-<name>.log per VM
├── vm/                               — runtime state (git-ignored)
│   ├── base/                         — the downloaded base image (Ubuntu 24.04 or Debian 12, DISTRO-selected)
│   ├── disks/                        — per-VM qcow2 overlays (server/agent/nexus)
│   └── seeds/                        — per-VM cloud-init seed ISOs (nexus/server/agent)
├── vendor/                           — vendored gems (git-ignored; bundle install writes here)
└── …
```

No state is kept outside this tree. `vm/`, `logs/`, `.run/` and `vendor/`
are git-ignored and regenerated by the make targets.

---

## Makefile reference

Run `make` (or `make help`) to list targets. Summary:

**Distro variants.** Every target takes `DISTRO=ubuntu|debian` (default
`ubuntu`): the base image, guest user, gecos, seed, disks, inventory
`ansible_user`, SSH user, vendored playbook and Terraform plan all follow
it. For a persistent selection, copy `.env.example` to `.env` and set
`DISTRO=debian` — resolution order is environment/command line > `.env` >
built-in default (`ubuntu`). To override per invocation, prefix with
`DISTRO=debian`:

```bash
make converge DISTRO=debian
make check DISTRO=debian
```



| target | what it does |
|--------|--------------|
| `download-base` | fetch + checksum-verify the distro base image (idempotent; also implied by `disks`) |
| `install-root` | install host toolchain (incl. the pinned kubectl) — sudo apt on Linux (interactive password); Homebrew as regular user on macOS |
| `preflight` | tool / KVM / SSH key / port / disk-space checks; exits non-zero on hard failure |
| `vm-bootstrap` | inventory + seed + disks — makes the VMs launchable |
| `seed` | build per-VM cloud-init seed ISOs (nexus + server + agent) |
| `disks` | create per-VM qcow2 disks (idempotent) |
| `inventory` | regenerate the Ansible inventory + group vars |
| `vm-start` | launch all three VMs, headless (nexus first, then server, then agent) |
| `vm-stop` | stop all three VMs gracefully (cluster down first, then nexus; SIGTERM → SIGKILL) |
| `vm-status` | report pidfile/port state for all three VMs |
| `vm-teardown` | stop + wipe everything (keeps the base image) |
| `vm-teardown-wipe-base` | same + also wipes the downloaded base image |
| `ssh-server` / `ssh-agent` / `ssh-nexus` | interactive shell in the respective VM |
| `kubectl-setup` | make kubectl usable by the guest user on the server VM (idempotent) |
| `kubectl-host` | copy the server VM's kubeconfig snapshot to the host machine (local kubectl client; never clobbers ~/.kube/config) |
| `lint` | run ansible-lint over the vendored `rke2-ansible/` tree (same check the pre-commit hook enforces) |
| `pre-commit` | run every pre-commit hook against the whole repo (what the commit hook enforces) |
| `terraform-validate` | validate the production-shape mock for the selected DISTRO (`terraform init` + `validate` + `fmt -check`; plan dir is `terraform/` for ubuntu, `terraform/debian/` for debian) |
| `converge` | run the RKE2 playbook (server then agent), then re-assert kubectl access; `EXTRA_ARGS` passthrough |
| `converge-tags` | same as converge with a tag, e.g. `EXTRA_ARGS="--tags cis"` |
| `deps` | install vendored serverspec gems (first-time setup for `check`) |
| `check` | Serverspec state checks (one run per VM: nexus, server, agent) |
| `verify` | confirm `kubectl get nodes` works from the server VM (root) |
| `tmux-lab` | open a tmux tab with ssh panes for the cluster nodes + a live console pane (`CONSOLE_CMD` to override; the console command inherits the selected `DISTRO`) |
| `clean` | remove logs, pidfiles, sockets (keep VMs + disks) |
| `clean-all` | stop + wipe everything (alias for `vm-teardown`) |

### Key shared env vars

`Makefile` pins the lab constants in `scripts/common.sh` and forwards the
following as defaults:

| var | default | used for |
|-----|---------|----------|
| `DISTRO` | resolved via `.env`, env or command line; `ubuntu` if unset | distro variant: base image, guest user (`ubuntu`/`debian`), playbook (`site.yml`/`site-debian12.yml`) and Terraform plan (`terraform/`/`terraform/debian/`) — see `scripts/common.sh` |
| `NEXUS_SSH_PORT` | `10024` | host port forward to the Nexus VM's sshd |
| `SERVER_SSH_PORT` / `AGENT_SSH_PORT` | `10022` / `10023` | host port forwards to the cluster VMs |
| `NEXUS_PORT` | `8081` | HTTP port inside the Nexus VM |
| `NEXUS_ADMIN_PASSWORD` | `admin123` | Nexus API admin password (seed + checks) |
| `SSH_KEY` | `~/.ssh/id_ed25519` | host SSH key injected into the seeds and used by ssh/ansible |

The same constants flow through the seed, the inventory, the VMs and the
checks — by construction, never copy-pasted between files.

---

## Terraform mock

The `terraform/` directory is a **mock of the production deployment shape**:
three OpenStack VMs (server, agent, nexus) on one shared cluster network
+ subnet (`192.168.123.0/24`), static IPs via neutron ports, and a security
group opening SSH + the cluster API ports. Nothing here is applied locally;
it exists so the production intent is preserved and reviewable. Validate it
with:

```bash
make terraform-validate
```

A real apply against an OpenStack cloud only needs `image_id`, `flavor_id`
and the key pair to be supplied — see `terraform/README.md`.

The **Debian 12 variant** of the mock lives in `terraform/debian/` — the
same resources with the image help re-pointed at the Debian 12 (bookworm)
generic cloud image. It is selected automatically by
`make terraform-validate DISTRO=debian` and validated separately; the
two plans stay byte-identical except for the image help and branding.

---

## Linting & git workflow

The repo is a git repo with a pre-commit hook that **forces linting to
pass before the commit lands** — the same standard as the rest of the
team, and the same check CI will run.

One-time setup (per clone):

```bash
uv tool install ansible-lint              # uv installs an isolated env per tool
uv tool install pre-commit
export PATH="$HOME/.local/bin:$PATH"     # make the two tools resolvable
pre-commit install                      # installs the .git/hooks/pre-commit hook
```

What the hook does:

- Its `language: system` hook runs `ansible-lint .` inside
  `rke2-ansible/` (with that directory's own `.ansible-lint` config).
- It only fires when staged files touch `rke2-ansible/` — plain docs or
  scripts-only commits don't pay the lint cost.
- It fails the commit when lint fails (0 failures required; the vendored
  `.ansible-lint` also skips the 63 pre-existing warnings the upstream
  tree triggers — `var-naming[no-role-prefix]` and `ignore-errors` — so
  the check is at 0 warnings too).
- `git commit --no-verify` bypasses it when you really mean to.

Manual checks (identical to the hook):

```bash
make lint                    # the lint check itself, same entry point as the hook
make pre-commit              # every hook against all files (incl. any future hooks)
pre-commit run --all-files   # the tool directly
```

If the hook reports a failure and you are confident it is stale, run
`pre-commit run --all-files` yourself and check the output — or just
fix the flagged lines.

---

## How to change the cluster

| knob | where | how |
|------|-------|-----|
| RKE2 version | `inventory/group_vars/all.yml` (`rke2_install_version`) | bump the pin, then `make converge`. **Also bump `RAW_PROXY_REMOTE_URL` in `scripts/common.sh`** — the raw proxy remote URL must match the pinned release (or the bootstrap's raw-proxy fetch 404s) |
| Nexus image | `scripts/generate-seed.sh` (`NEXUS_IMAGE`) | bump the tag **and** the digest together (same edit), then `make seed` + `make vm-stop + make vm-start` |
| Nexus admin password | `scripts/common.sh` (`NEXUS_ADMIN_PASSWORD`) | edit, then `make seed` + `make vm-stop + make vm-start` |
| Nexus repositories | `scripts/generate-seed.sh` (bootstrap script) | edit the repo-creation payloads + see `/service/rest/v1` |
| Cluster vars | `inventory/group_vars/all.yml` (`cluster_rke2_config`) | add RKE2 config (e.g. `selinux: true`), then `make converge` |
| Per-node config | `inventory/group_vars/rke2_servers.yml` / `rke2_agents.yml` | use `group_rke2_config` or per-host `host_rke2_config` |
| SSH key | `~/.ssh/id_ed25519` | replace both halves, re-run `make seed`, `make vm-stop/start` |
| VM sizing | `scripts/common.sh` (`VM_CPUS`/`VM_MEMORY`/`VM_DISK_SIZE`) | edit, then `make disks` + `make vm-start` |
| Nexus VM sizing | `scripts/common.sh` (`NEXUS_VM_CPUS`/`NEXUS_VM_MEMORY`/`NEXUS_VM_DISK_SIZE`) | edit, then `make disks` + `make vm-start` |
| CNI | `inventory/group_vars/all.yml` (`cluster_rke2_config: cni`) | edit (`canal` now `calico`), then `make converge` |
| Calico node-IP override | `templates/addons/rke2-calico-config.yaml` | edit the pin, then `make converge` (manifest re-syncs onto the server) |
| Registry mirror | `templates/registries.yaml` | edit the endpoint/mirror config, then `make converge` (file re-syncs onto the nodes) |
| Base image | `scripts/common.sh` (`BASE_URL`) | edit + `make download-base` (checksum-verified), then `make disks` |
| Distro variant | `scripts/common.sh` (`DISTRO`) | set `DISTRO=debian` on any target — base image, guest user, playbook and plan follow; or put it in `.env` (see below) for a persistent default |

Regenerate the inventory after editing: `make seed disks` is idempotent
and safe; `make converge` will reconcile the VMs against the new pin.

---

## VM status and control

```bash
make vm-status      # pidfile + port state
make vm-start       # idempotent — no-op if already running
make vm-stop        # graceful stop; the cluster comes down first, then nexus
make vm-status      # confirm the VMs are down
```

Logs live in `logs/rke2-{server,agent,nexus}.log` (serial console).
Pidfiles live in `.run/`.

## Teardown

```bash
make vm-teardown                       # keep the base image
make vm-teardown-wipe-base             # wipe everything, incl. base image
```

`teardown-vms.sh` stops the VMs, removes disks, seeds, pidfiles, logs
and the generated inventory. The base image is kept by default
(`--wipe-base` removes it).

## Troubleshooting

- **`preflight` fails on `bundle`** — run `make deps` (or
  Linux: `sudo bash scripts/install-as-root.sh` · macOS: `bash scripts/install-as-root.sh` (regular user) — if you haven't yet).
- **`preflight` warns about `terraform`** — run
  Linux: `sudo bash scripts/install-as-root.sh` · macOS: `bash scripts/install-as-root.sh` (regular user); `make terraform-validate` needs
  it.
- **VMs start but SSH times out** — confirm the multicast segment port and the
  three SSH forwards are up (`make vm-status`), then check
  `logs/rke2-*.log` for boot spam.
- **Ansible cannot reach a VM** — confirm the slirp forward is up
  (`make vm-status`) and the SSH key matches
  `inventory/hosts.yml` (`ansible_ssh_private_key_file`).
- **Agent fails to join** — the playbook waits for the server to be
  ready; confirm `make vm-status` shows all three VMs up and
  `make verify` passes from the server.
- **Nexus VM boots but the API never comes up** — check the serial console
  (`logs/rke2-nexus.log`) and the cloud-init bootstrap output; the
  bootstrap script waits up to 10 min for the API before failing.
- **containerd pulls fail / tarball 404** — confirm Nexus is reachable
  from the cluster VMs on the shared segment and that the bootstrap
  created the `docker-proxy` / `rke2-tarball-proxy` repositories
  (`make ssh-nexus`, then `curl -u admin:admin123
  http://127.0.0.1:8081/service/rest/v1/repositories`).
- **Calico down (`rke2-canal-*` crash-looping, pods stuck
  `ContainerCreating`, no pod IPs)** — the canal CNI flexvol init
  container traps (SIGILL) on this QEMU guest. The cluster uses
  `cni: calico`; if you reverted to `canal`, switch back and re-converge.
- **`calico-node` on the agent crash-loops with "conflicting node
  detected: IPv4 address conflict"** — Calico autodetected the
  management NIC (slirp `10.0.2.15/24`, shared by both VMs). The repo
  pins the node address to the Kubernetes InternalIP via
  `templates/addons/rke2-calico-config.yaml` (`kubernetes: NodeInternalIP`);
  re-apply it with `make converge` if the pin is lost.
- **`calico-node` / `coredns` crash-loops on boot with "CPU does not
  support x86-64-v2"** — RKE2/Calico/CoreDNS images need x86-64-v2
  (SSE4.2/POPCNT/…). The VMs launch with `-cpu host` under KVM
  (the default when `/dev/kvm` is writable) or `-cpu x86-64-v2` as a
  fallback; check `logs/rke2-*.log` / `make vm-status` and `VM_CPU` in
  `scripts/common.sh`. On macOS there is no KVM and VMs always run under TCG
  emulation — first boots are much slower and the cloud images are x86_64
  regardless of the host arch.
- **`kubectl` permission denied as the guest user** — the stig task re-asserts
  `0750`/`0600` modes on the rke2 tree on every converge. Re-run
  `make kubectl-setup` to restore the guest user's access (see "kubectl
  access" above).
- **Host `kubectl` cannot connect** — the snapshot was copied before a
  server restart, or the ssh port forward is not running. Refresh the
  server snapshot (`make kubectl-setup`) and the host copy
  (`make kubectl-host`), then re-check the port-forward (see the
  "kubectl, from the host" section).
- **`kubectl` cannot connect / TLS errors from `~/.kube/config`** — the
  snapshot is stale after a server restart. Re-run `make kubectl-setup`
  to copy the current kubeconfig.
- **SSH unreachable right after boot / no network at all** — the
  seed must apply netplan (via cloud-init's `network:` Format v2). If
  the boot log shows `systemd-networkd-wait-online` hanging and no
  netplan render lines, the seed was generated with the old
  write_files-only approach and the cluster NIC never got an address.
  Regenerate the seeds (`make seed`) and reboot.
- **Converge fails at `Wait for k8s apiserver` / stale etcd** — the
  server was provisioned with a different advertise-address than the
  pinned one (or a previous run changed it). Wipe the etcd state and
  restart the server, then re-run converge:

  ```bash
  ssh -p 10022 <guest-user>@127.0.0.1
  sudo systemctl stop rke2-server
  sudo rm -rf /var/lib/rancher/rke2/server/db
  sudo systemctl start rke2-server
  # from the host, then:
  make converge
  ```

---

## Design decisions

A short rationale for the load-bearing choices. The seed, the inventory,
the VMs and the checks all derive from the same constants precisely so
they cannot drift.

- **Multicast socket netdev instead of the old listen/connect socket.**
  The original topology wired the two cluster VMs together with a
  listen/connect socket; Nexus was unreachable from inside the cluster.
  The multicast socket binds `230.0.0.1:9001` with
  `localaddr=127.0.0.1` and delivers L2 to every client on the segment —
  containerd, the raw tarball proxy, and SSH on the mgmt NIC all
  traverse the same segment, and Nexus sits behind it reachable from both
  cluster VMs.
- **Multicast over DHCP/static-NAT on the cluster NIC.** The cluster
  segment is static (see the network layout); the mgmt NIC uses slirp/DHCP
  only for SSH and outbound egress. Keeping the data plane on the static
  VLAN and the admin plane on the slirp NAT is what lets the mgmt NIC be
  auto-assigned while the cluster NIC is pinned.
- **Pinned everything.** RKE2 (`v1.36.6+rke2r2`), Nexus (tag + digest),
  Terraform (v1.17.2, sha256-verified), cloud image (Ubuntu 24.04 or
  Debian 12, `DISTRO`-selected and checksum-verified at fetch time). A
  bumped dependency = one edit in the seed/inventory script + one
  re-converge.
- **Idempotent seeds & disks.** `make seed disks` are safe to re-run; the
  seed builder overwrites the ISO, the disk builder no-ops on existing
  overlays. State lives in `vm/` (and the Nexus named volume); nothing
  is kept elsewhere.
- **No secrets to rotate by hand.** SSH key injection is via cloud-init
  `ssh_authorized_keys` (the seed carries the host public key); the Nexus
  password is pinned in `common.sh` and flows to the seed, the inventory
  and the checks by construction.
- **Multicast + the Nexus VM are the two new moving parts
  of the 3-node design.** Nexus's cloud-init bootstrap accepts the EULA
  and creates the two repositories idempotently, so the repositories
  cannot silently go missing on boot.
- **Serverspec over fixtures.** State checks are deterministic, stateless,
  and use-the-host's-SSH, so CI can rely on them without a fixture
  factory.
- **Terraform as a production-shape mock, not a real deploy.** The local
  lab is QEMU; the mock documents the production OpenStack shape so the
  intent is reviewable with `terraform validate` without credentials.
