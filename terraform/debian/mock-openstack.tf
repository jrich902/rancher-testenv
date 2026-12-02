# Mock of the production OpenStack deployment shape — Debian 12 (bookworm)
# variant (see README.md in this dir, and the top-level README).
#
# NOT applied locally — the lab itself is QEMU (see the top-level README).
# This file is intentionally written against the real production shape so its
# semantics are verifiable with `terraform validate`/`fmt`, and so a real
# apply against an OpenStack cloud only needs image_id, flavor_id and the
# key pair to be supplied.

# The shared cluster segment — mirrors the local lab's static cluster VLAN.
resource "openstack_networking_network_v2" "cluster" {
  name           = "cluster"
  description    = "lab cluster segment (matches the QEMU lab's static 192.168.123.0/24)"
  admin_state_up = "true"
}

resource "openstack_networking_subnet_v2" "cluster" {
  name       = "cluster"
  network_id = openstack_networking_network_v2.cluster.id
  cidr       = var.cluster_cidr
  ip_version = 4
}

# SSH + cluster API egress/ingress for the lab.
resource "openstack_networking_secgroup_v2" "lab" {
  name        = "lab"
  description = "lab cluster (ssh + apiserver)"
}

resource "openstack_networking_secgroup_rule_v2" "ssh" {
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = var.ssh_port
  port_range_max    = var.ssh_port
  remote_ip_prefix  = "0.0.0.0/0"
  security_group_id = openstack_networking_secgroup_v2.lab.id
}

resource "openstack_networking_secgroup_rule_v2" "cluster_api" {
  # Node-to-node traffic stays inside the cluster segment.
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = var.cluster_apiserver_ports[0]
  port_range_max    = var.cluster_apiserver_ports[length(var.cluster_apiserver_ports) - 1]
  remote_ip_prefix  = var.cluster_cidr
  security_group_id = openstack_networking_secgroup_v2.lab.id
}

# Static-IP ports: the cluster VLAN pins each node's address exactly as the
# QEMU lab pins them on its socket-netdev segment.
resource "openstack_networking_port_v2" "server" {
  name               = "rke2-server-net"
  network_id         = openstack_networking_network_v2.cluster.id
  admin_state_up     = "true"
  security_group_ids = [openstack_networking_secgroup_v2.lab.id]

  fixed_ip {
    subnet_id  = openstack_networking_subnet_v2.cluster.id
    ip_address = var.server_ip
  }
}

resource "openstack_networking_port_v2" "agent" {
  name               = "rke2-agent-net"
  network_id         = openstack_networking_network_v2.cluster.id
  admin_state_up     = "true"
  security_group_ids = [openstack_networking_secgroup_v2.lab.id]

  fixed_ip {
    subnet_id  = openstack_networking_subnet_v2.cluster.id
    ip_address = var.agent_ip
  }
}

resource "openstack_networking_port_v2" "nexus" {
  name               = "nexus-net"
  network_id         = openstack_networking_network_v2.cluster.id
  admin_state_up     = "true"
  security_group_ids = [openstack_networking_secgroup_v2.lab.id]

  fixed_ip {
    subnet_id  = openstack_networking_subnet_v2.cluster.id
    ip_address = var.nexus_ip
  }
}

# The three nodes. image_id/flavor_id default to "" so the mock validates
# without credentials; set them for a real apply.
resource "openstack_compute_instance_v2" "server" {
  name      = "rke2-server"
  image_id  = var.image_id
  flavor_id = var.flavor_id
  key_pair  = var.key_pair_name

  network {
    port = openstack_networking_port_v2.server.id
  }
}

resource "openstack_compute_instance_v2" "agent" {
  name      = "rke2-agent"
  image_id  = var.image_id
  flavor_id = var.flavor_id
  key_pair  = var.key_pair_name

  network {
    port = openstack_networking_port_v2.agent.id
  }
}

# The Nexus VM: the cluster pulls its docker images and the RKE2 tarball
# through this node. It is a first-class node, not a sidecar — same sizing
# as the workers by design (see README.md).
resource "openstack_compute_instance_v2" "nexus" {
  name      = "nexus"
  image_id  = var.image_id
  flavor_id = var.flavor_id
  key_pair  = var.key_pair_name

  network {
    port = openstack_networking_port_v2.nexus.id
  }
}
