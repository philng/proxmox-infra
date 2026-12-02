variable "node_name" {
  description = "Proxmox node the guests live on (shown in the left tree of the web UI)"
  type        = string
  default     = "pve"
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
