# Fedora CoreOS VM, set up by machine-setup (its "coreos" profile).
#
# Off until fedora_enabled is true (scripts/setup-bitwarden.sh asks and saves
# TF_VAR_fedora_enabled to .env), so no apply creates a VM by surprise.
# Before it's created:
#   1. ansible-playbook playbooks/vm-media.yml   (the CoreOS image, your SSH keys)
#   2. The TofuGuests token (scripts/token-role.sh guests). The read-only
#      token can't create VMs.
# Settings live in ansible/inventory/group_vars/all/fedora.yml.
#
# The disk is imported once from Fedora CoreOS's Proxmox VE image. CoreOS
# reads its hostname, static address and the `core` user's SSH keys from the
# cloud-init drive. playbooks/fedora.yml does everything after that.

locals {
  fedora = yamldecode(file("${path.module}/../ansible/inventory/group_vars/all/fedora.yml"))

  # Written by playbooks/vm-media.yml from https://github.com/<you>.keys.
  fedora_keys_file = "${path.module}/../.generated/github-ssh-keys.pub"
  fedora_ssh_keys = concat(
    fileexists(local.fedora_keys_file) ? [for k in split("\n", file(local.fedora_keys_file)) : trimspace(k) if trimspace(k) != ""] : [],
    # The VM's own key from Bitwarden (guest/fedora/ssh-public-key), as on the other guests.
    var.fedora_enabled ? [trimspace(tls_private_key.guest["fedora"].public_key_openssh)] : [],
  )
}

variable "fedora_enabled" {
  description = "Create the Fedora CoreOS VM. Leave false until the image is on the node and the token has the TofuGuests role."
  type        = bool
  default     = false
}

resource "proxmox_virtual_environment_vm" "fedora" {
  count       = var.fedora_enabled ? 1 : 0
  node_name   = var.node_name
  vm_id       = local.fedora.fedora_vm_id
  name        = local.fedora.fedora_hostname
  description = "Fedora CoreOS (machine-setup). Managed by OpenTofu (proxmox-infra)."
  tags        = ["tofu"]

  machine       = "q35"
  bios          = "ovmf"
  on_boot       = true
  started       = true
  scsi_hardware = "virtio-scsi-single"
  boot_order    = ["scsi0"]

  operating_system {
    type = "l26"
  }

  # CoreOS has no QEMU guest agent; with it on, tofu would wait for it.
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

  # Imported once from the CoreOS image and grown to fedora_disk_gb (CoreOS
  # grows its root filesystem to fit on the first boot). Never changed after.
  disk {
    datastore_id = var.vm_datastore
    file_id      = "${local.fedora.coreos_image_storage}:iso/${local.fedora.coreos_image}"
    file_format  = "raw"
    interface    = "scsi0"
    size         = local.fedora.fedora_disk_gb
    discard      = "on"
    ssd          = true
    iothread     = true
  }

  # Proxmox's cloud-init drive, on the local drives too. q35 has ide0 and ide2.
  initialization {
    datastore_id = var.vm_datastore
    interface    = "ide2"

    ip_config {
      ipv4 {
        address = "${local.fedora.fedora_ip}/${local.fedora.fedora_prefix}"
        gateway = local.fedora.fedora_gateway
      }
    }

    dns {
      servers = local.fedora.fedora_nameservers
    }

    user_account {
      username = "core"
      keys     = local.fedora_ssh_keys
    }
  }

  # `qm terminal 111` reaches the console.
  serial_device {}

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
      # Only read on the first boot; later key changes go through Ansible.
      initialization,
    ]
    precondition {
      condition     = length(local.fedora_ssh_keys) > 1
      error_message = "No GitHub SSH keys for the Fedora CoreOS VM yet: run (cd ansible && VIA_LAN=1 ansible-playbook playbooks/vm-media.yml) first. It writes .generated/github-ssh-keys.pub, and says so if it thinks the VM is off."
    }
  }
}
