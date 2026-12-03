mock_provider "proxmox" {}

run "cloudflared_vm_matches_the_hand_built_one" {
  command = plan

  assert {
    condition     = proxmox_virtual_environment_vm.cloudflared.vm_id == 201
    error_message = "cloudflared must be VM 201"
  }
  assert {
    condition     = proxmox_virtual_environment_vm.cloudflared.cpu[0].cores == 1 && proxmox_virtual_environment_vm.cloudflared.memory[0].dedicated == 1024
    error_message = "cloudflared must have 1 core and 1024 MB"
  }
  assert {
    condition     = proxmox_virtual_environment_vm.cloudflared.network_device[0].firewall == true
    error_message = "cloudflared NIC must have the firewall on"
  }
  assert {
    condition     = proxmox_virtual_environment_vm.cloudflared.network_device[0].mac_address == "BC:24:11:B9:C3:C7"
    error_message = "cloudflared MAC must stay pinned so its DHCP reservation survives a rebuild"
  }
}

run "sites_vm_matches_the_hand_built_one" {
  command = plan

  assert {
    condition     = proxmox_virtual_environment_vm.sites.vm_id == 202
    error_message = "sites must be VM 202"
  }
  assert {
    condition     = proxmox_virtual_environment_vm.sites.cpu[0].cores == 2 && proxmox_virtual_environment_vm.sites.memory[0].dedicated == 6144
    error_message = "sites must have 2 cores and 6144 MB"
  }
  assert {
    condition     = proxmox_virtual_environment_vm.sites.network_device[0].mac_address == "BC:24:11:D8:FD:C7"
    error_message = "sites MAC must stay pinned so its DHCP reservation survives a rebuild"
  }
}

run "both_vms_boot_a_fresh_copy_of_the_pinned_image" {
  command = plan

  assert {
    condition = alltrue([
      for vm in [proxmox_virtual_environment_vm.cloudflared, proxmox_virtual_environment_vm.sites] :
      vm.disk[0].import_from == "local:import/fedora-coreos-45.20261030.3.1-qemu.x86_64.qcow2" && vm.disk[0].size == 10 && vm.disk[0].interface == "scsi0" && vm.disk[0].datastore_id == "local-lvm"
    ])
    error_message = "both VMs must import the pinned FCOS image onto a 10 GB scsi0 disk on local-lvm"
  }
  assert {
    condition = alltrue([
      for vm in [proxmox_virtual_environment_vm.cloudflared, proxmox_virtual_environment_vm.sites] :
      vm.network_device[0].bridge == "vmbr0" && vm.scsi_hardware == "virtio-scsi-pci" && vm.node_name == "wwel"
    ])
    error_message = "both VMs must sit on vmbr0, virtio-scsi-pci, node wwel"
  }
}
