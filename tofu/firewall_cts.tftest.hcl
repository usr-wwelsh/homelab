mock_provider "proxmox" {}

variables {
  adguard_ip        = "198.51.100.10"
  pve_host_ip       = "198.51.100.2"
  dev_machine_ip    = "198.51.100.22"
  cloudflared_ip    = "198.51.100.201"
  sites_ip          = "198.51.100.202"
  lan_cidr          = "198.51.100.0/24"
  firewall_enforced = ["adguard", "forgejo", "runner", "turbolab", "npm", "suricata"]
}

run "every_container_denies_inbound_by_default_and_leaves_outbound_open" {
  command = plan

  assert {
    condition = alltrue([
      for k, o in proxmox_virtual_environment_firewall_options.ct :
      o.enabled == true && o.input_policy == "DROP" && o.output_policy == "ACCEPT" && o.dhcp == true && o.ndp == true
    ])
    error_message = "every container must drop inbound by default, keep outbound open, and allow DHCP and NDP so addressing keeps working"
  }
  assert {
    condition     = toset(keys(proxmox_virtual_environment_firewall_options.ct)) == toset(["adguard", "forgejo", "runner", "turbolab", "npm", "suricata"])
    error_message = "options must exist for adguard, forgejo, runner, turbolab, npm and suricata"
  }
  assert {
    condition = alltrue([
      for k, o in proxmox_virtual_environment_firewall_options.ct : o.vm_id == null && o.container_id == lookup({ adguard = 100, forgejo = 101, runner = 104, turbolab = 105, npm = 106, suricata = 107 }, k)
    ])
    error_message = "each container's options must target its own container id"
  }
}

run "ssh_is_open_to_the_dev_machine_only_on_every_container" {
  command = plan

  assert {
    condition = alltrue([
      for k, r in proxmox_virtual_environment_firewall_rules.ct :
      length([for x in r.rule : x if x.type == "in" && x.action == "ACCEPT" && x.dport == "22"]) == 1
      && length([for x in r.rule : x if x.type == "in" && x.action == "ACCEPT" && x.dport == "22" && x.source == var.dev_machine_ip && x.proto == "tcp"]) == 1
    ])
    error_message = "every container must accept ssh from the dev machine only"
  }
}

run "no_container_accepts_the_vms_except_adguard_dns" {
  command = plan

  assert {
    condition = alltrue([
      for k, r in proxmox_virtual_environment_firewall_rules.ct :
      toset([for x in r.rule : x.source if x.type == "in" && x.action == "DROP" && x.source != null]) == toset([var.cloudflared_ip, var.sites_ip])
    ])
    error_message = "every container must drop the cloudflared and sites VMs so a compromised VM cannot reach it"
  }
  assert {
    condition = alltrue([
      for k, r in proxmox_virtual_environment_firewall_rules.ct :
      min([for i, x in r.rule : i if x.type == "in" && x.action == "DROP" && x.source == var.sites_ip]...) < min(concat([for i, x in r.rule : i if x.type == "in" && x.action == "ACCEPT" && x.source == var.lan_cidr && x.dport != "53"], [999])...)
    ])
    error_message = "the VM drops must come before any accept from the LAN, rules match top to bottom"
  }
  assert {
    condition = length([
      for x in proxmox_virtual_environment_firewall_rules.ct["adguard"].rule : x if x.type == "in" && x.action == "ACCEPT" && x.dport == "53" && x.source == var.lan_cidr
    ]) == 2
    error_message = "adguard must serve dns over udp and tcp to the LAN, VMs included"
  }
  assert {
    condition = alltrue([
      for k, r in proxmox_virtual_environment_firewall_rules.ct : length([for x in r.rule : x if x.type == "in" && x.action == "ACCEPT" && x.dport == "53"]) == (k == "adguard" ? 2 : 0)
    ])
    error_message = "only adguard may accept dns"
  }
}

run "each_container_opens_exactly_its_own_service_ports" {
  command = plan

  assert {
    condition = alltrue([
      for k, want in {
        adguard  = ["tcp/80->198.51.100.0/24", "tcp/53->198.51.100.0/24", "udp/53->198.51.100.0/24"]
        forgejo  = ["tcp/3000->198.51.100.0/24"]
        runner   = []
        turbolab = []
        npm      = ["tcp/80->198.51.100.0/24", "tcp/443->198.51.100.0/24", "tcp/81->198.51.100.22"]
        suricata = ["tcp/5636->198.51.100.0/24"]
        } : toset([
          for x in proxmox_virtual_environment_firewall_rules.ct[k].rule : "${x.proto}/${x.dport}->${x.source}"
          if x.type == "in" && x.action == "ACCEPT" && x.dport != "22" && x.proto != "icmp"
      ]) == toset(want)
    ])
    error_message = "each container must open only its own service ports: adguard 53 and 80, forgejo 3000, npm 80 and 443 with 81 for the dev machine only, suricata 5636"
  }
}

run "ping_is_allowed_from_the_lan_only" {
  command = plan

  assert {
    condition = alltrue([
      for k, r in proxmox_virtual_environment_firewall_rules.ct :
      length([for x in r.rule : x if x.type == "in" && x.action == "ACCEPT" && x.proto == "icmp" && x.source == var.lan_cidr]) == 1
    ])
    error_message = "every container must answer ping from the LAN so reachability checks keep working"
  }
}

run "a_container_is_enforced_only_when_named" {
  command = plan

  variables {
    firewall_enforced = ["forgejo"]
  }

  assert {
    condition     = proxmox_virtual_environment_firewall_options.ct["forgejo"].enabled == true && proxmox_virtual_environment_firewall_options.ct["adguard"].enabled == false && proxmox_virtual_environment_firewall_options.ct["npm"].enabled == false
    error_message = "only containers named in firewall_enforced may be enforced"
  }
}
