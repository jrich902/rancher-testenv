# Rancher RKE2 on QEMU

A local 2-node Kubernetes cluster (one `rke2-server` + one `rke2-agent`)
built from scratch on a plain Ubuntu 24.04 VM image, **backed by a third VM
running Nexus 3** as the shared repository manager. Containerd pulls and the
pinned RKE2 tarball both flow through Nexus; containerd pulls come from a
docker proxy, and the tarball from a raw proxy. No hypervisor management, no
cloud — just headless QEMU and a pinned copy of the unofficial Ansible
playbook.

Everything lives in this repository directory. No cluster state is kept
elsewhere, and no state persists between teardowns.

---

## Architecture

```
                    ┌──────────────────────────────────────────────────────────┐
                    │  host (Linux, x86_64, KVM)                                │
                    │                                                          │
   SSH / Ansible ◄──┼── slirp mgmt NIC (DHCP)                                   │
   127.0.0.1:10022/23/24                                                        │
                    │   ┌────────────────┐   ┌──────────────────┐                │
   cluster VLAN ◄───┼───┤  rke2-server   │   │  rke2-agent      │                │
   192.168.123.0/24 │   │ CLUSTER NIC    │   │ CLUSTER NIC      │                │
   (6443/9345)      │   │ 192.168.123.10 │◄───┼──► 192.168.123.11 │                │
                    │   │                │   │                │                │
                    │   │ multicast netdev (mcast=230.0.0.1:9001)              │
                    │   │   │          │                     │                │
                    │   │   └──────────┼─────────────────┘                │
                    │   │              ▼                                      │
                    │   │        ┌───────────────┐                           │
                    │   │        │  nexus-vm     │  192.168.123.20            │
                    │   │        │  (Nexus 3)    │  serves the cluster       │
                    │   │        └───────────────┘                           │
                    │   └──────────────── same multicast segment ──────────┘   │
                    └──────────────────────────────────────────────────────────┘
```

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

## Sizing

| resource | value |
|----------|-------|
| vCPUs    | 2 per VM (host: 8 cores) |
| RAM      | 4 GB per VM (host: 60 GB) |
| Disk     | 16 GB qcow2 per cluster VM (backed by a shared base image); Nexus VM: 20 GB qcow2 |
| RKE2     | `v1.36.6+rke2r2` (pinned) |
| Nexus    | `sonatype/nexus3:3.98.3` (pinned by digest, amd64) |
| Image    | `ubuntu-24.04-server-cloudimg-amd64.img` (~592 MB) |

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
- `make preflight` checks that the multicast port and the three SSH
  forwards are free before the VMs are launched.

## CNI

The cluster runs **Calico** as its CNI (`cluster_rke2_config: { cni:
calico }` in `inventory/group_vars/all.yml`). RKE2's default is `canal`,
but its `flexvol-driver` init container traps (SIGILL, exit code 132)
right after start on this QEMU v2.5+ guest, so the canal DaemonSet never
becomes ready and pod networking (and CoreDNS) never comes up. Calico is
the supported alternative; switching is a one-line config change +
re-converge (see the "How to change the cluster" table).

Calico also needs one deliberate override, applied as a repo-local
manifest (`templates/addons/rke2-calico-config.yaml`, copied onto the
first server by `rke2_manifest_config_directory`, applied on startup and
on file change). The rke2 calico chart leaves
`nodeAddressAutodetectionV4` empty by default, and — because the rke2
cluster sets `global.clusterCIDRv4` — the chart then injects
`firstFound: true`. Interface selection scans the interface list and
picks the management NIC (slirp, `10.0.2.15/24`, shared by both VMs), so
the agent's `calico-node` crash-loops with "conflicting node detected:
IPv4 address conflict". The override pins the node address to the
Kubernetes-reported InternalIP instead:

```yaml
spec:
  valuesContent: |-
    installation:
      calicoNetwork:
        nodeAddressAutodetectionV4:
          kubernetes: NodeInternalIP
```

---

## Quick start

**Prerequisites.** The VMs are built with QEMU and provisioned with
Ansible. One-time, as root:

```bash
sudo bash scripts/install-as-root.sh   # installs qemu, ansible, ruby, libssl-dev, ...
```

Then, as your regular user, verify the host is ready:

```bash
make preflight                # tools, KVM, SSH key, disk space, ports
```

Build the per-VM artifacts (idempotent):

```bash
make seed disks               # cloud-init seed ISOs + per-VM qcow2 disks
```

Launch the VMs (headless, daemonized). Nexus comes up **first** — the
cluster pulls its artifacts through it, so the Nexus VM must be up and
answering before the server boots:

```bash
make vm-start
```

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
server and why it must be reachable from the cluster VMs.

Check state and confirm the cluster is real:

```bash
make check                    # serverspec against nexus + server + agent
make verify                   # kubectl from the server VM (sudo; NOPASSWD on guest)
```

Or open the lab tab — the cluster nodes logged in over ssh, and the
console pane live-streaming a command (default: `make check`):

```bash
make tmux-lab                          # ssh panes + live serverspec output
make tmux-lab CONSOLE_CMD='make converge 2>&1'
```

**kubectl access:** kubectl works directly in the server VM for the
`ubuntu` user. `make converge` chains `make kubectl-setup`, which makes
the rke2 tree traversable/executable (`data/` and the version dir are
`0755`, the `kubectl` binary is `0755`), symlinks `/usr/local/bin/kubectl`
to the rke2 kubectl, and writes a kubeconfig snapshot to
`~/.kube/config` (mode `600`, owned by `ubuntu`). The stig task in the
rke2-ansible role re-asserts `0750`/`0600` modes on every converge, so
if the playbook was run by hand, re-run `make kubectl-setup` to restore
it:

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

Tear down when done:

```bash
make vm-teardown              # stop VMs + wipe disks/seeds/logs/inventory
```

---

## Makefile reference

Run `make` (or `make help`) to list targets. Summary:

| target | what it does |
|--------|--------------|
| `install-root` | sudo install of the root toolchain (sudo, interactive password) |
| `preflight` | tool / KVM / SSH key / port / disk-space checks; exits non-zero on hard failure |
| `seed` | build per-VM cloud-init seed ISOs (nexus + server + agent) |
| `disks` | create per-VM qcow2 disks (idempotent) |
| `vm-bootstrap` | inventory + seed + disks — makes the VMs launchable |
| `vm-start` | launch all three VMs, headless (nexus first, then server, then agent) |
| `vm-stop` | stop all three VMs gracefully (cluster down first, then nexus; SIGTERM → SIGKILL) |
| `vm-status` | report pidfile/port state for all three VMs |
| `vm-teardown` | stop + wipe everything (keeps the base image) |
| `vm-teardown-wipe-base` | same + also wipes the downloaded base image |
| `ssh-server` | interactive shell in the server VM |
| `ssh-agent` | interactive shell in the agent VM |
| `ssh-nexus` | interactive shell in the nexus VM |
| `inventory` | regenerate the Ansible inventory + group vars |
| `deps` | install vendored serverspec gems (first-time setup for `check`) |
| `converge` | run the RKE2 playbook (server then agent), then re-assert kubectl access; `EXTRA_ARGS` passthrough |
| `converge-tags` | same as converge with a tag, e.g. `EXTRA_ARGS="--tags cis"` |
| `kubectl-setup` | make kubectl usable by the `ubuntu` user on the server VM (idempotent) |
| `lint` | run ansible-lint over the vendored `rke2-ansible/` tree (same check the pre-commit hook enforces) |
| `pre-commit` | run every pre-commit hook against the whole repo (what the commit hook enforces) |
| `terraform-validate` | validate the production-shape mock (`terraform init` + `validate` + `fmt -check`, offline-safe except for the init download) |
| `check` | Serverspec state checks (one run per VM: nexus, server, agent) |
| `verify` | confirm `kubectl get nodes` works from the server VM (root) |
| `tmux-lab` | open a tmux tab with ssh panes for the cluster nodes + a live console pane (`CONSOLE_CMD` to override) |
| `clean` | remove logs, pidfiles, sockets (keep VMs + disks) |
| `clean-all` | stop + wipe everything (alias for `vm-teardown`) |

## Terraform mock (production shape)

The `terraform/` directory is a **mock of the production deployment shape**:
three OpenStack VMs (server, agent, nexus) on one shared cluster network
+ subnet (`192.168.123.0/24`), static IPs via neutron ports, and a security
group opening SSH + the cluster API ports. Nothing here is applied locally;
it exists so the production intent is reviewable. Validate it with:

```bash
make terraform-validate
```

A real apply against an OpenStack cloud only needs `image_id`, `flavor_id`
and the key pair to be supplied — see `terraform/README.md`.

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

## How to change the cluster

| knob | where | how |
|------|-------|-----|
| RKE2 version | `inventory/group_vars/all.yml` (`rke2_install_version`) | bump the pin, then `make converge` |
| Nexus image | `scripts/generate-seed.sh` (`NEXUS_IMAGE`) | bump the tag **and** the digest together (same edit), then `make seed` + `make vm-stop/start nexus` |
| Nexus admin password | `scripts/common.sh` (`NEXUS_ADMIN_PASSWORD`) | edit, then `make seed` + `make vm-stop/start nexus` |
| Nexus repositories | `scripts/generate-seed.sh` (bootstrap script) | edit the repo-creation payloads + see `/service/rest/v1` |
| Cluster vars | `inventory/group_vars/all.yml` (`cluster_rke2_config`) | add RKE2 config (e.g. `selinux: true`), then `make converge` |
| Per-node config | `inventory/group_vars/rke2_servers.yml` / `rke2_agents.yml` | use `group_rke2_config` or per-host `host_rke2_config` |
| SSH key | `~/.ssh/id_ed25519` | replace both halves, re-run `make seed`, `make vm-stop/start` |
| VM sizing | `scripts/common.sh` (`VM_CPUS`/`VM_MEMORY`/`VM_DISK_SIZE`) | edit, then `make disks` + `make vm-start` |
| Nexus VM sizing | `scripts/common.sh` (`NEXUS_VM_CPUS`/`NEXUS_VM_MEMORY`/`NEXUS_VM_DISK_SIZE`) | edit, then `make disks` + `make vm-start` |
| CNI | `inventory/group_vars/all.yml` (`cluster_rke2_config: cni`) | edit (`canal` now `calico`), then `make converge` |
| Calico node-IP override | `templates/addons/rke2-calico-config.yaml` | edit the pin, then `make converge` (manifest re-syncs onto the server) |
| Base image | `scripts/common.sh` (`BASE_URL`) | edit + download, then `make disks` |

Regenerate the inventory after editing: `make seed disks` is idempotent
and safe; `make converge` will reconcile the VMs against the new pin.

## How to run (is this a VM? is it broken?)

```bash
make vm-status      # pidfile + port state
make vm-start       # idempotent — no-op if already running
make vm-stop        # graceful stop; --keep-base not needed
make vm-status      # confirm the VMs are down
```

Logs live in `logs/rke2-{server,agent,nexus}.log` (serial console).
Pidfiles live in `.run/`.

## How to run (teardown)

```bash
make vm-teardown                       # keep the base image
make vm-teardown-wipe-base             # wipe everything, incl. base image
```

`teardown-vms.sh` stops the VMs, removes disks, seeds, pidfiles, logs
and the generated inventory. The base image is kept by default
(`--wipe-base` removes it).

## Troubleshooting

- **`preflight` fails on `bundle`** — run `make deps` (or
  `sudo bash scripts/install-as-root.sh` if you haven't yet).
- **`preflight` warns about `terraform`** — run
  `sudo bash scripts/install-as-root.sh`; `make terraform-validate` needs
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
  `scripts/common.sh`.
- **`kubectl` permission denied as `ubuntu`** — the stig task re-asserts
  `0750`/`0600` modes on the rke2 tree on every converge. Re-run
  `make kubectl-setup` to restore the ubuntu access (see "kubectl access"
  above).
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
  ssh -p 10022 ubuntu@127.0.0.1
  sudo systemctl stop rke2-server
  sudo rm -rf /var/lib/rancher/rke2/server/db
  sudo systemctl start rke2-server
  # from the host, then:
  make converge
  ```
