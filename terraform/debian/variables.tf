# Inputs for the production-shape mock — Debian 12 (bookworm) variant
# (see README.md in this dir).
#
# Defaults mirror the local QEMU lab's static cluster VLAN (192.168.123.0/24)
# so the mock stays internally consistent. Before a real `terraform apply` you
# must override image_id and flavor_id — they identify real OpenStack resources.

variable "cluster_cidr" {
  description = "CIDR for the shared cluster segment (matches the local lab)."
  type        = string
  default     = "192.168.123.0/24"
}

variable "server_ip" {
  description = "Static IP for rke2-server on the cluster segment."
  type        = string
  default     = "192.168.123.10"
}

variable "agent_ip" {
  description = "Static IP for rke2-agent on the cluster segment."
  type        = string
  default     = "192.168.123.11"
}

variable "nexus_ip" {
  description = "Static IP for the Nexus VM on the cluster segment."
  type        = string
  default     = "192.168.123.20"
}

variable "image_id" {
  description = <<-EOT
    ID of the production cloud image (e.g. the Debian 12 (bookworm) cloud
    image that the QEMU lab pins for the Debian variant). Required for a
    real apply; the empty default exists so `terraform validate` works
    without real credentials.
  EOT
  type        = string
  default     = ""
}

variable "flavor_id" {
  description = <<-EOT
    ID of the OpenStack flavor for the lab VMs (matches the 2-vCPU/4 GB
    sizing in the local lab). Required for a real apply; the empty default
    exists so `terraform validate` works without real credentials.
  EOT
  type        = string
  default     = ""
}

variable "key_pair_name" {
  description = "Name of the OpenStack key pair used to reach the VMs (must exist in the production cloud)."
  type        = string
  default     = "lab-ssh-key"
}

variable "ssh_port" {
  description = "Security group ingress port for SSH (the lab listens on TCP 22)."
  type        = number
  default     = 22
}

variable "cluster_apiserver_ports" {
  description = "Extra cluster-to-cluster API ports opened for the Kubernetes API (6443) and RKE2 join (9345)."
  type        = list(number)
  default     = [6443, 9345]
}
