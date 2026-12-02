# Nexus + OpenStack — production-shape mock (Ubuntu 24.04 variant)

This directory is the **Ubuntu 24.04 variant** of the production-shape mock.
The local lab is QEMU (see the top-level `README.md`); nothing here is
applied locally. It exists so the production intent is preserved and
reviewable with `terraform validate` / `terraform fmt`, and so a real apply
against an OpenStack cloud only needs `image_id`, `flavor_id` and the key
pair to be supplied.

> **Debian 12?** The sibling `terraform/debian/` directory carries the
> Debian 12 (bookworm) variant — same resources, same statics, with the
> image help re-pointed at the Debian 12 generic cloud image. It is
> selected by `make terraform-validate DISTRO=debian`.

## What it models

The production cluster is three OpenStack VMs on one shared segment:

| node      | role                                                              |
|-----------|-------------------------------------------------------------------|
| server    | RKE2 server — kube-apiserver :6443, RKE2 join :9345, containerd    |
| agent     | RKE2 agent                                                        |
| nexus     | Nexus 3 repository manager — the cluster pulls images + the pinned RKE2 tarball through it |

The resources in `mock-openstack.tf` mirror the local lab's semantics:

- One shared cluster network + subnet (`192.168.123.0/24`) — this is the
  same static VLAN the QEMU lab uses.
- Per-node static IPs (`192.168.123.10/11/20`) via neutron ports with
  `fixed_ip` — the same pinning the QEMU lab does at boot time.
- One security group for SSH and the cluster API ports.
- Three compute instances, all attached to their static-IP ports.

## What it does NOT model

- Floating IPs / a public egress — SSH is assumed to arrive over the
  cluster segment's static IPs; the production cloud may sit behind a
  floating IP or Bastion.
- NAT / outbound internet — where the lab uses per-VM slirp NATs, the
  production cloud uses its normal egress (the RKE2 tarball proxy and
  docker proxy keep the cluster's registry traffic internal; the mgmt
  network is only needed for SSH).
- The actual cloud image and flavor IDs — set `image_id` / `flavor_id`
  per your cloud; they default to empty so the mock validates without
  credentials.

## Local check (no cloud credentials needed)

```bash
make terraform-validate
```

or directly:

```bash
cd terraform
terraform init -backend=false -input=false
terraform validate
terraform fmt -check -recursive -diff
```

`terraform validate` requires the OpenStack provider to be downloaded by
`terraform init` (network access), so it is documented here rather than
wired into `make check`. `terraform fmt` is offline-safe.

## Real apply

```bash
terraform init
terraform plan \
  -var='image_id=<prod-image-id>' \
  -var='flavor_id=<prod-flavor-id>' \
  -var='key_pair_name=<prod-key-pair>'
terraform apply \
  -var='image_id=<prod-image-id>' \
  -var='flavor_id=<prod-flavor-id>' \
  -var='key_pair_name=<prod-key-pair>'
```

The provider reads the usual `OS_*` environment variables (`OS_AUTH_URL`,
`OS_USERNAME`, `OS_PASSWORD`, `OS_PROJECT_NAME`, ...) — see the
[OpenStack provider docs](https://registry.terraform.io/providers/terraform-provider-openstack/openstack/latest/docs).

## Config files

| file | role |
|------|------|
| `versions.tf` | Terraform + provider pin |
| `variables.tf` | inputs (IPs, CIDR, sizing, ports, `image_id`/`flavor_id`/key pair) |
| `mock-openstack.tf` | the mock itself: network, subnet, security group, static-IP ports, 3 instances |
| `outputs.tf` | discovery outputs |
