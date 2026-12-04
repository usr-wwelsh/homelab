mock_provider "proxmox" {}

variables {
  adguard_ip        = "198.51.100.10"
  pve_host_ip       = "198.51.100.2"
  dev_machine_ip    = "198.51.100.22"
  cloudflared_ip    = "198.51.100.201"
  sites_ip          = "198.51.100.202"
  suricata_ip       = "198.51.100.107"
  lan_cidr          = "198.51.100.0/24"
  firewall_enforced = ["sites", "cloudflared"]
}

run "both_vm_nics_go_through_the_firewall" {
  command = plan

  assert {
    condition     = proxmox_virtual_environment_vm.sites.network_device[0].firewall == true && proxmox_virtual_environment_vm.cloudflared.network_device[0].firewall == true
    error_message = "both VM NICs must have firewall=1 or the rules are never applied"
  }
}

run "both_vms_deny_by_default_in_both_directions" {
  command = plan

  assert {
    condition = alltrue([
      for o in [proxmox_virtual_environment_firewall_options.sites, proxmox_virtual_environment_firewall_options.cloudflared] :
      o.enabled == true && o.input_policy == "DROP" && o.output_policy == "DROP" && o.dhcp == true
    ])
    error_message = "both VMs must enable the firewall with DROP in and out, and allow DHCP so the pinned leases keep working"
  }
  assert {
    condition     = proxmox_virtual_environment_firewall_options.sites.vm_id == 202 && proxmox_virtual_environment_firewall_options.cloudflared.vm_id == 201
    error_message = "options must target VM 202 (sites) and VM 201 (cloudflared)"
  }
}

run "sites_accepts_only_cloudflared_on_8080_the_dev_machine_on_22_and_5080_and_ct107_on_5080" {
  command = plan

  assert {
    condition     = length([for r in proxmox_virtual_environment_firewall_rules.sites.rule : r if r.type == "in"]) == 4
    error_message = "sites must have exactly four inbound rules"
  }
  assert {
    condition     = length([for r in proxmox_virtual_environment_firewall_rules.sites.rule : r if r.type == "in" && r.action == "ACCEPT" && r.proto == "tcp" && r.dport == "8080" && r.source == var.cloudflared_ip]) == 1
    error_message = "sites must accept 8080/tcp from the cloudflared VM only (flows row 3)"
  }
  assert {
    condition     = length([for r in proxmox_virtual_environment_firewall_rules.sites.rule : r if r.type == "in" && r.action == "ACCEPT" && r.proto == "tcp" && r.dport == "22" && r.source == var.dev_machine_ip]) == 1
    error_message = "sites must accept 22/tcp from the dev machine only (flows row 4)"
  }
  assert {
    condition     = length([for r in proxmox_virtual_environment_firewall_rules.sites.rule : r if r.type == "in" && r.action == "ACCEPT" && r.proto == "tcp" && r.dport == "5080" && r.source == var.dev_machine_ip]) == 1
    error_message = "sites must accept the OpenObserve UI on 5080/tcp from the dev machine (flows row 5)"
  }
  assert {
    condition     = length([for r in proxmox_virtual_environment_firewall_rules.sites.rule : r if r.type == "in" && r.action == "ACCEPT" && r.proto == "tcp" && r.dport == "5080" && r.source == var.suricata_ip]) == 1
    error_message = "sites must accept 5080/tcp from CT107 only, for the Suricata alert push (flows row 15)"
  }
}

run "cloudflared_accepts_nothing_inbound" {
  command = plan

  assert {
    condition     = length([for r in proxmox_virtual_environment_firewall_rules.cloudflared.rule : r if r.type == "in"]) == 0
    error_message = "cloudflared dials out to Cloudflare, it must accept no inbound traffic"
  }
}

run "sites_egress_reaches_only_the_listed_lan_hosts" {
  command = plan

  assert {
    condition = toset([
      for r in proxmox_virtual_environment_firewall_rules.sites.rule : "${r.proto}/${r.dport}->${r.dest}"
      if r.type == "out" && r.action == "ACCEPT" && r.dest != null
      ]) == toset([
      "udp/53->198.51.100.10", "tcp/53->198.51.100.10", "tcp/8006->198.51.100.2",
    ])
    error_message = "sites may reach only AdGuard 53 and the Proxmox API on 8006 (flows rows 7, 9), time comes from the KVM PTP clock"
  }
  assert {
    condition     = length([for r in proxmox_virtual_environment_firewall_rules.sites.rule : r if r.type == "out" && r.action == "ACCEPT" && r.dest == var.cloudflared_ip]) == 0
    error_message = "sites must never be allowed to reach the cloudflared VM"
  }
}

run "cloudflared_egress_is_tunnel_dns_time_and_the_sites_hop" {
  command = plan

  assert {
    condition = toset([
      for r in proxmox_virtual_environment_firewall_rules.cloudflared.rule : "${r.proto}/${r.dport}->${r.dest}"
      if r.type == "out" && r.action == "ACCEPT" && r.dest != null
      ]) == toset([
      "udp/53->198.51.100.10", "tcp/53->198.51.100.10", "tcp/8080->198.51.100.202",
    ])
    error_message = "cloudflared may reach only AdGuard 53 and the sites VM on 8080 (flows rows 3, 7)"
  }
  assert {
    condition = alltrue([
      for p in ["tcp", "udp"] :
      length([for r in proxmox_virtual_environment_firewall_rules.cloudflared.rule : r if r.type == "out" && r.action == "ACCEPT" && r.proto == p && r.dport == "7844" && r.dest == null]) == 1
    ])
    error_message = "cloudflared must reach the Cloudflare edge on 7844 over udp and tcp (flows row 2)"
  }
}

run "private_ranges_are_dropped_before_443_is_opened_to_the_internet" {
  command = plan

  assert {
    condition = alltrue([
      for rules in [proxmox_virtual_environment_firewall_rules.sites.rule, proxmox_virtual_environment_firewall_rules.cloudflared.rule] :
      toset([for r in rules : r.dest if r.type == "out" && r.action == "DROP"]) == toset(["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "169.254.0.0/16"])
    ])
    error_message = "every VM must drop RFC1918, CGNAT and link-local egress so a compromised VM cannot pivot across the LAN or tailnet"
  }
  assert {
    condition = alltrue([
      for rules in [proxmox_virtual_environment_firewall_rules.sites.rule, proxmox_virtual_environment_firewall_rules.cloudflared.rule] :
      max([for i, r in rules : i if r.type == "out" && r.action == "DROP"]...) < min([for i, r in rules : i if r.type == "out" && r.action == "ACCEPT" && r.dest == null && r.dport == "443"]...)
    ])
    error_message = "the private-range drops must come before the open 443 rule, rules match top to bottom"
  }
  assert {
    condition = alltrue([
      for rules in [proxmox_virtual_environment_firewall_rules.sites.rule, proxmox_virtual_environment_firewall_rules.cloudflared.rule] :
      max([for i, r in rules : i if r.type == "out" && r.action == "ACCEPT" && r.dest != null]...) < min([for i, r in rules : i if r.type == "out" && r.action == "DROP"]...)
    ])
    error_message = "the named LAN host accepts must come before the private-range drops"
  }
}

run "each_vm_is_enforced_only_when_named_in_firewall_enforced" {
  command = plan

  variables {
    firewall_enforced = ["sites"]
  }

  assert {
    condition     = proxmox_virtual_environment_firewall_options.sites.enabled == true && proxmox_virtual_environment_firewall_options.cloudflared.enabled == false
    error_message = "only VMs named in firewall_enforced may be enforced, so rollout is staged one VM at a time"
  }
}

run "nothing_is_enforced_by_default" {
  command = plan

  variables {
    firewall_enforced = []
  }

  assert {
    condition     = proxmox_virtual_environment_firewall_options.sites.enabled == false && proxmox_virtual_environment_firewall_options.cloudflared.enabled == false
    error_message = "an empty firewall_enforced must write the rules without enforcing them"
  }
}
