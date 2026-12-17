# The Claude admin VM (VMID 190): Claude Code with this repo, reached only
# through Remote Control, an outbound connection (docs/CLAUDE-ADMIN.md).
# On the node it gets nothing but the gate (playbooks/claude-gate.yml).
#
# Off until claude_admin_enabled is true (scripts/claude-admin-setup.sh asks
# and saves TF_VAR_claude_admin_enabled to .env). Before it's created:
#   1. ansible-playbook playbooks/vm-media.yml   (the Debian image, your SSH keys)
#   2. The TofuGuests token (scripts/token-role.sh guests).
# Settings live in ansible/inventory/group_vars/all/claude-admin.yml.
#
# Everything is on local-lvm: the disk, the EFI disk and the cloud-init
# drive. playbooks/claude-admin.yml does everything inside.

locals {
  claude_admin = yamldecode(file("${path.module}/../ansible/inventory/group_vars/all/claude-admin.yml"))

  # Written by playbooks/vm-media.yml from https://github.com/<you>.keys:
  # your login on the VM, for Ansible and break-glass.
  claude_admin_keys_file = "${path.module}/../.generated/github-ssh-keys.pub"
  claude_admin_ssh_keys = fileexists(local.claude_admin_keys_file) ? [
    for k in split("\n", file(local.claude_admin_keys_file)) : trimspace(k) if trimspace(k) != ""
  ] : []

  # A fixed MAC so UniFi can keep a reservation, made once and kept in the
  # (encrypted) state rather than in git. scripts/hosts.sh lists it.
  claude_admin_mac = var.claude_admin_enabled ? upper(join(":", concat(
    ["BC", "24", "11"],
    regexall("..", random_id.claude_admin_mac[0].hex),
  ))) : null
}

variable "claude_admin_enabled" {
  description = "Create the Claude admin VM. Leave false until its image is on the node and the token has the TofuGuests role."
  type        = bool
  default     = false
}

resource "random_id" "claude_admin_mac" {
  count       = var.claude_admin_enabled ? 1 : 0
  byte_length = 3
}

resource "proxmox_virtual_environment_vm" "claude_admin" {
  count       = var.claude_admin_enabled ? 1 : 0
  node_name   = var.node_name
  vm_id       = local.claude_admin.claude_admin_vm_id
  name        = local.claude_admin.claude_admin_hostname
  description = "Claude Code admin for proxmox-infra (docs/CLAUDE-ADMIN.md). Managed by OpenTofu (proxmox-infra)."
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

  # No guest agent: the cloud image has none, tofu would wait for it, and
  # nothing here needs it (playbooks/claude-admin.yml keeps it uninstalled).
  agent {
    enabled = false
  }

  cpu {
    cores = local.claude_admin.claude_admin_cores
    type  = "host"
  }

  memory {
    dedicated = local.claude_admin.claude_admin_memory_mb
  }

  efi_disk {
    datastore_id      = var.vm_datastore
    type              = "4m"
    pre_enrolled_keys = false
  }

  # Imported once from the Debian cloud image and grown to claude_admin_disk_gb
  # (cloud-init grows the filesystem on the first boot). Never changed after.
  disk {
    datastore_id = var.vm_datastore
    file_id      = "${local.claude_admin.claude_admin_image_storage}:iso/${local.claude_admin.claude_admin_image}"
    file_format  = "raw"
    interface    = "scsi0"
    size         = local.claude_admin.claude_admin_disk_gb
    discard      = "on"
    ssd          = true
    iothread     = true
  }

  initialization {
    datastore_id = var.vm_datastore
    interface    = "ide2"

    # UniFi hands out the address (reserve the MAC there).
    ip_config {
      ipv4 {
        address = "dhcp"
      }
    }

    # Your login, with your GitHub keys and passwordless sudo (cloud-init's
    # default). Claude's own account has no sudo (playbooks/claude-admin.yml).
    user_account {
      username = local.admin_user
      keys     = local.claude_admin_ssh_keys
    }
  }

  serial_device {}

  network_device {
    bridge      = var.vm_bridge
    model       = "virtio"
    mac_address = local.claude_admin_mac
    vlan_id     = lookup(local.guest_vlans, "claude-admin", null)
    firewall    = true # outbound only, plus SSH to the node (playbooks/firewall.yml)
  }

  lifecycle {
    prevent_destroy = true # like every guest (scripts/check-guards.sh)
    ignore_changes = [
      disk,
      efi_disk,
      # Only read on the first boot; later changes go through Ansible.
      initialization,
    ]
    precondition {
      condition     = length(local.claude_admin_ssh_keys) > 0
      error_message = "No GitHub SSH keys for the Claude admin VM yet: run (cd ansible && ansible-playbook playbooks/vm-media.yml) first. It writes .generated/github-ssh-keys.pub."
    }
  }
}
