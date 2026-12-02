# Terraform pin for the production-shape mock — Debian 12 (bookworm) variant
# (see README.md in this dir).
#
# Only required by `terraform init`/`validate` — the local lab itself is
# QEMU and never uses Terraform. The mock documents what the production
# deployment would look like: three VMs on a shared cluster segment with
# static IPs, a pinned image/flavor, and a security group for SSH.
terraform {
  required_version = ">= 1.17.0"

  required_providers {
    openstack = {
      source  = "terraform-provider-openstack/openstack"
      version = "~> 3.5.0"
    }
  }
}
