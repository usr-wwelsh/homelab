provider "proxmox" {}

variable "node_name" {
  type    = string
  default = "wwel"
}

locals {
  fcos_image = "local:import/fedora-coreos-45.20261030.3.1-qemu.x86_64.qcow2"
}

resource "proxmox_virtual_environment_vm" "cloudflared" {
  vm_id         = 201
  name          = "cloudflared"
  node_name     = var.node_name
  started       = false
  boot_order    = ["scsi0"]
  scsi_hardware = "virtio-scsi-pci"

  operating_system {
    type = "l26"
  }

  cpu {
    cores = 1
  }

  memory {
    dedicated = 1024
  }

  network_device {
    bridge      = "vmbr0"
    firewall    = true
    mac_address = "BC:24:11:B9:C3:C7"
  }

  disk {
    datastore_id = "local-lvm"
    interface    = "scsi0"
    size         = 10
    file_format  = "raw"
    import_from  = local.fcos_image
  }

  lifecycle {
    ignore_changes = [kvm_arguments, started]
  }
}

resource "proxmox_virtual_environment_vm" "sites" {
  vm_id         = 202
  name          = "sites"
  node_name     = var.node_name
  started       = false
  boot_order    = ["scsi0"]
  scsi_hardware = "virtio-scsi-pci"

  operating_system {
    type = "l26"
  }

  cpu {
    cores = 2
  }

  memory {
    dedicated = 6144
  }

  network_device {
    bridge      = "vmbr0"
    firewall    = true
    mac_address = "BC:24:11:D8:FD:C7"
  }

  disk {
    datastore_id = "local-lvm"
    interface    = "scsi0"
    size         = 10
    file_format  = "raw"
    import_from  = local.fcos_image
  }

  disk {
    datastore_id      = "local-lvm"
    interface         = "scsi1"
    path_in_datastore = "vm-9999-disk-0"
    size              = 32
    file_format       = "raw"
    discard           = "on"
    backup            = false
  }

  disk {
    datastore_id      = "local-lvm"
    interface         = "scsi2"
    path_in_datastore = "vm-9998-disk-0"
    size              = 16
    file_format       = "raw"
    discard           = "on"
    backup            = false
  }

  lifecycle {
    ignore_changes = [kvm_arguments, started, hook_script_file_id]
  }
}
