# Convenience outputs for humans applying the mock — Debian 12 (bookworm)
# variant (see README.md in this dir).
#
# The instance/network resources persist across applies; these exist so the
# cluster's static IPs are discoverable without spelunking state.

output "cluster_subnet" {
  description = "CIDR for the shared cluster segment."
  value       = var.cluster_cidr
}

output "rke2_server_ip" {
  description = "Static IP of rke2-server."
  value       = var.server_ip
}

output "rke2_agent_ip" {
  description = "Static IP of rke2-agent."
  value       = var.agent_ip
}

output "nexus_ip" {
  description = "Static IP of the Nexus VM."
  value       = var.nexus_ip
}
