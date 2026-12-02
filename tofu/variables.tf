variable "node_name" {
  description = "Proxmox node the guests live on (shown in the left tree of the web UI)"
  type        = string
  default     = "pve"
}

# Only needed if you enable state encryption in versions.tf
# variable "state_passphrase" {
#   type      = string
#   sensitive = true
# }
