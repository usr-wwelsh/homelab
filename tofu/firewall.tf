variable "adguard_ip" {
  type = string
}

variable "pve_host_ip" {
  type = string
}

variable "dev_machine_ip" {
  type = string
}

variable "cloudflared_ip" {
  type = string
}

variable "suricata_ip" {
  type = string
}

variable "sites_ip" {
  type = string
}

variable "firewall_enforced" {
  type    = list(string)
  default = []
}

locals {
  private_ranges = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "169.254.0.0/16"]
}

resource "proxmox_virtual_environment_firewall_options" "sites" {
  node_name     = var.node_name
  vm_id         = proxmox_virtual_environment_vm.sites.vm_id
  enabled       = contains(var.firewall_enforced, "sites")
  input_policy  = "DROP"
  output_policy = "DROP"
  dhcp          = true
  macfilter     = true
}

resource "proxmox_virtual_environment_firewall_options" "cloudflared" {
  node_name     = var.node_name
  vm_id         = proxmox_virtual_environment_vm.cloudflared.vm_id
  enabled       = contains(var.firewall_enforced, "cloudflared")
  input_policy  = "DROP"
  output_policy = "DROP"
  dhcp          = true
  macfilter     = true
}

resource "proxmox_virtual_environment_firewall_rules" "sites" {
  node_name = var.node_name
  vm_id     = proxmox_virtual_environment_vm.sites.vm_id

  rule {
    type    = "in"
    action  = "ACCEPT"
    proto   = "tcp"
    dport   = "8080"
    source  = var.cloudflared_ip
    comment = "flows 3: cloudflared to nginx"
  }
  rule {
    type    = "in"
    action  = "ACCEPT"
    proto   = "tcp"
    dport   = "22"
    source  = var.dev_machine_ip
    comment = "flows 4: dev machine ssh"
  }
  rule {
    type    = "in"
    action  = "ACCEPT"
    proto   = "tcp"
    dport   = "5080"
    source  = var.dev_machine_ip
    comment = "flows 5: dev machine openobserve ui"
  }
  rule {
    type    = "in"
    action  = "ACCEPT"
    proto   = "tcp"
    dport   = "5080"
    source  = var.suricata_ip
    comment = "flows 15: ct107 suricata alert push"
  }
  rule {
    type    = "out"
    action  = "ACCEPT"
    proto   = "udp"
    dport   = "53"
    dest    = var.adguard_ip
    comment = "flows 7: dns"
  }
  rule {
    type    = "out"
    action  = "ACCEPT"
    proto   = "tcp"
    dport   = "53"
    dest    = var.adguard_ip
    comment = "flows 7: dns"
  }
  rule {
    type    = "out"
    action  = "ACCEPT"
    proto   = "tcp"
    dport   = "8006"
    dest    = var.pve_host_ip
    comment = "flows 9: vitalSVG api"
  }
  dynamic "rule" {
    for_each = local.private_ranges
    content {
      type    = "out"
      action  = "DROP"
      dest    = rule.value
      comment = "no lan or tailnet pivot"
    }
  }
  rule {
    type    = "out"
    action  = "ACCEPT"
    proto   = "tcp"
    dport   = "443"
    comment = "flows 6, 8, 12, 13: images, sync, updates"
  }
}

resource "proxmox_virtual_environment_firewall_rules" "cloudflared" {
  node_name = var.node_name
  vm_id     = proxmox_virtual_environment_vm.cloudflared.vm_id

  rule {
    type    = "out"
    action  = "ACCEPT"
    proto   = "udp"
    dport   = "53"
    dest    = var.adguard_ip
    comment = "flows 7: dns"
  }
  rule {
    type    = "out"
    action  = "ACCEPT"
    proto   = "tcp"
    dport   = "53"
    dest    = var.adguard_ip
    comment = "flows 7: dns"
  }
  rule {
    type    = "out"
    action  = "ACCEPT"
    proto   = "tcp"
    dport   = "8080"
    dest    = var.sites_ip
    comment = "flows 3: proxy to nginx"
  }
  dynamic "rule" {
    for_each = local.private_ranges
    content {
      type    = "out"
      action  = "DROP"
      dest    = rule.value
      comment = "no lan or tailnet pivot"
    }
  }
  rule {
    type    = "out"
    action  = "ACCEPT"
    proto   = "udp"
    dport   = "7844"
    comment = "flows 2: tunnel quic"
  }
  rule {
    type    = "out"
    action  = "ACCEPT"
    proto   = "tcp"
    dport   = "7844"
    comment = "flows 2: tunnel http2"
  }
  rule {
    type    = "out"
    action  = "ACCEPT"
    proto   = "tcp"
    dport   = "443"
    comment = "flows 12, 13, 14: updates, image pull"
  }
}
