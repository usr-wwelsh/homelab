variable "lan_cidr" {
  type = string
}

locals {
  cts = {
    adguard = {
      id   = 100
      pre  = [{ proto = "udp", dport = "53", source = var.lan_cidr }, { proto = "tcp", dport = "53", source = var.lan_cidr }]
      post = [{ proto = "tcp", dport = "80", source = var.lan_cidr }]
    }
    forgejo = {
      id   = 101
      pre  = []
      post = [{ proto = "tcp", dport = "3000", source = var.lan_cidr }]
    }
    runner = {
      id   = 104
      pre  = []
      post = []
    }
    turbolab = {
      id   = 105
      pre  = []
      post = []
    }
    npm = {
      id   = 106
      pre  = []
      post = [{ proto = "tcp", dport = "80", source = var.lan_cidr }, { proto = "tcp", dport = "443", source = var.lan_cidr }, { proto = "tcp", dport = "81", source = var.dev_machine_ip }]
    }
    suricata = {
      id   = 107
      pre  = []
      post = [{ proto = "tcp", dport = "5636", source = var.lan_cidr }]
    }
  }
}

resource "proxmox_virtual_environment_firewall_options" "ct" {
  for_each = local.cts

  node_name     = var.node_name
  container_id  = each.value.id
  enabled       = contains(var.firewall_enforced, each.key)
  input_policy  = "DROP"
  output_policy = "ACCEPT"
  dhcp          = true
  ndp           = true
}

resource "proxmox_virtual_environment_firewall_rules" "ct" {
  for_each = local.cts

  node_name    = var.node_name
  container_id = each.value.id

  dynamic "rule" {
    for_each = each.value.pre
    content {
      type    = "in"
      action  = "ACCEPT"
      proto   = rule.value.proto
      dport   = rule.value.dport
      source  = rule.value.source
      comment = "service open to the lan, vms included"
    }
  }
  dynamic "rule" {
    for_each = [var.cloudflared_ip, var.sites_ip]
    content {
      type    = "in"
      action  = "DROP"
      source  = rule.value
      comment = "a compromised vm must not reach the lan"
    }
  }
  rule {
    type    = "in"
    action  = "ACCEPT"
    proto   = "tcp"
    dport   = "22"
    source  = var.dev_machine_ip
    comment = "ssh from the dev machine only"
  }
  rule {
    type    = "in"
    action  = "ACCEPT"
    proto   = "icmp"
    source  = var.lan_cidr
    comment = "ping from the lan"
  }
  dynamic "rule" {
    for_each = each.value.post
    content {
      type    = "in"
      action  = "ACCEPT"
      proto   = rule.value.proto
      dport   = rule.value.dport
      source  = rule.value.source
      comment = "service port"
    }
  }
}
