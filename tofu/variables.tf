variable "node_name" {
  description = "Proxmox node name (the left tree of the web UI). scripts/setup-bitwarden.sh saves it to .env as TF_VAR_node_name."
  type        = string
  default     = "pve"
}

variable "guest_vlan_ids" {
  description = "Extra VLAN tags per guest, on top of guest_vlans in ansible/inventory/group_vars/all/lan.yml (these win). Needs a VLAN-aware bridge (docs/NETWORK.md)."
  type        = map(number)
  default     = {}
}

locals {
  # VLAN tag per guest: lan.yml's guest_vlans, then any TF_VAR_guest_vlan_ids.
  # A guest that isn't listed is untagged.
  lan_vars = yamldecode(file("${path.module}/../ansible/inventory/group_vars/all/lan.yml"))
  guest_vlans = merge(
    try(local.lan_vars.guest_vlans, null) == null ? {} : local.lan_vars.guest_vlans,
    var.guest_vlan_ids,
  )
}

variable "proxmox_ssh_address" {
  description = "How tofu reaches the node over SSH: its Tailscale name (primary) or LAN IP (fallback)"
  type        = string
  default     = "pve"
}

variable "state_passphrase" {
  description = "Encrypts state and plans. Comes from Bitwarden via scripts/load-secrets.sh."
  type        = string
  sensitive   = true
}
