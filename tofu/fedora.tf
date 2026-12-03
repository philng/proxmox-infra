# Fedora server VM, installed unattended with machine-setup's server image.
#
# Off until fedora_enabled is true (scripts/setup-bitwarden.sh asks and saves
# TF_VAR_fedora_enabled to .env), so no apply creates a VM by surprise.
# Before it's created:
#   1. ansible-playbook playbooks/vm-media.yml   (installer + kickstart disk)
#   2. The TofuGuests token (scripts/token-role.sh guests). The read-only
#      token can't create VMs.
# Settings live in ansible/inventory/group_vars/all/fedora.yml.
#
# On first boot the disk is empty, so it boots the installer (ide2), which
# finds its kickstart on the small OEMDRV disk (scsi1), installs onto scsi0
# and reboots into it. The installer stays attached (Proxmox won't start a
# VM whose ISO is gone); scsi0 comes first in the boot order from then on.

locals {
  fedora = yamldecode(file("${path.module}/../ansible/inventory/group_vars/all/fedora.yml"))
}

variable "fedora_enabled" {
  description = "Create the Fedora server VM. Leave false until the install media is on the node and the token has the TofuGuests role."
  type        = bool
  default     = false
}

resource "proxmox_virtual_environment_vm" "fedora" {
  count       = var.fedora_enabled ? 1 : 0
  node_name   = var.node_name
  vm_id       = local.fedora.fedora_vm_id
  name        = local.fedora.fedora_hostname
  description = "Fedora server (machine-setup). Managed by OpenTofu (proxmox-infra)."
  tags        = ["tofu"]

  machine       = "q35"
  bios          = "ovmf"
  on_boot       = true
  started       = true
  scsi_hardware = "virtio-scsi-single"
  boot_order    = ["scsi0", "ide2"]

  operating_system {
    type = "l26"
  }

  # The image has no QEMU guest agent; with it on, tofu would wait for it.
  agent {
    enabled = false
  }

  cpu {
    cores = local.fedora.fedora_cores
    type  = "host"
  }

  memory {
    dedicated = local.fedora.fedora_memory_mb
  }

  efi_disk {
    datastore_id      = var.vm_datastore
    type              = "4m"
    pre_enrolled_keys = false
  }

  # Created empty once; the installer fills it. Never changed after (ignore_changes).
  disk {
    datastore_id = var.vm_datastore
    file_format  = "raw"
    interface    = "scsi0"
    size         = local.fedora.fedora_disk_gb
    discard      = "on"
    ssd          = true
    iothread     = true
  }

  # The kickstart, as a small disk imported from the image vm-media.yml
  # built (the provider allows one CD-ROM, and the installer reads OEMDRV
  # from any disk). The kickstart only lets the installer use scsi0.
  disk {
    datastore_id = var.vm_datastore
    file_id      = "${local.fedora.fedora_iso_storage}:iso/${local.fedora.fedora_kickstart_image}"
    file_format  = "raw"
    interface    = "scsi1"
    size         = 1
  }

  # q35 only has ide0 and ide2.
  cdrom {
    interface = "ide2"
    file_id   = "${local.fedora.fedora_iso_storage}:iso/${local.fedora.fedora_installer_iso}"
  }

  network_device {
    bridge      = var.vm_bridge
    model       = "virtio"
    mac_address = local.fedora.fedora_mac
    vlan_id     = lookup(var.guest_vlan_ids, "fedora", null)
    firewall    = true # lets the Proxmox firewall filter this NIC (docs/NETWORK.md)
  }

  lifecycle {
    prevent_destroy = true
    ignore_changes = [
      disk,
      efi_disk,
      tpm_state,
      cdrom,
    ]
  }
}
