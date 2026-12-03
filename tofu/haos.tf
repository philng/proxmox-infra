# Home Assistant OS VM.
#
# Off until haos_enabled is true (scripts/setup-bitwarden.sh asks and saves
# TF_VAR_haos_enabled to .env), so no apply creates a VM by surprise. Before turning it on:
#   1. ansible-playbook playbooks/vm-media.yml   (puts the image on the node)
#   2. Use the TofuGuests token (docs/SAFETY.md). The read-only token can't
#      create VMs.
# The image version comes from ansible/inventory/group_vars/proxmox/haos.yml.

locals {
  haos = yamldecode(file("${path.module}/../ansible/inventory/group_vars/proxmox/haos.yml"))
}

variable "haos_enabled" {
  description = "Create the Home Assistant OS VM. Leave false until the image is on the node and the token has the TofuGuests role."
  type        = bool
  default     = false
}

variable "haos_vm_id" {
  description = "VMID for Home Assistant OS. Pick one that's free on the node."
  type        = number
  default     = 110
}

variable "vm_datastore" {
  description = "Existing Proxmox storage for VM disks, on the node's local drives (where the containers live too). Never a ZFS storage: scripts/check-plan.sh refuses one."
  type        = string
  default     = "local-lvm"

  validation {
    condition     = !can(regex("(?i)zfs", var.vm_datastore))
    error_message = "VM disks stay off ZFS. Use a storage on the local drives, e.g. local-lvm."
  }
}

variable "vm_bridge" {
  description = "Network bridge for guests"
  type        = string
  default     = "vmbr0"
}

resource "proxmox_virtual_environment_vm" "haos" {
  count       = var.haos_enabled ? 1 : 0
  node_name   = var.node_name
  vm_id       = var.haos_vm_id
  name        = "haos"
  description = "Home Assistant OS. Managed by OpenTofu (proxmox-infra)."
  tags        = ["tofu"]

  machine       = "q35"
  bios          = "ovmf"
  on_boot       = true
  started       = true
  scsi_hardware = "virtio-scsi-single"

  operating_system {
    type = "l26"
  }

  # HAOS ships the QEMU guest agent.
  agent {
    enabled = true
  }

  cpu {
    cores = 2
    type  = "host"
  }

  memory {
    dedicated = 4096
  }

  # HAOS doesn't boot with Secure Boot keys enrolled.
  efi_disk {
    datastore_id      = var.vm_datastore
    type              = "4m"
    pre_enrolled_keys = false
  }

  # Created once by importing the HAOS image, then left alone (ignore_changes).
  disk {
    datastore_id = var.vm_datastore
    file_id      = "${local.haos.haos_image_storage}:iso/haos_ova-${local.haos.haos_version}.img"
    file_format  = "raw"
    interface    = "scsi0"
    size         = 32
    discard      = "on"
    ssd          = true
    iothread     = true
  }

  network_device {
    bridge   = var.vm_bridge
    model    = "virtio"
    vlan_id  = lookup(var.guest_vlan_ids, "haos", null)
    firewall = true # lets the Proxmox firewall filter this NIC (docs/NETWORK.md)
  }

  lifecycle {
    prevent_destroy = true
    ignore_changes = [
      disk,
      efi_disk,
      tpm_state,
    ]
  }
}
