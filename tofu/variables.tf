variable "node_name" {
  description = "Proxmox node name (the left tree of the web UI). scripts/setup-bitwarden.sh saves it to .env as TF_VAR_node_name."
  type        = string
  default     = "pve"
}

variable "guest_vlan_ids" {
  description = "VLAN tag per guest, e.g. { haos = 30 }. Unset = untagged (today's setup). Needs a VLAN-aware bridge (docs/NETWORK.md)."
  type        = map(number)
  default     = {}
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
