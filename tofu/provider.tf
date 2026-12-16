# Bitwarden Secrets Manager is the only secrets store.
# access_token and organization_id come from BW_ACCESS_TOKEN and
# BW_ORGANIZATION_ID, and the endpoints from BW_API_URL / BW_IDENTITY_API_URL,
# which scripts/load-secrets.sh sets (US cloud unless .env says EU).
provider "bitwarden-secrets" {}

# Endpoint comes from PROXMOX_VE_ENDPOINT. The API token is read from
# Bitwarden (secret "proxmox/api-token"), so nothing secret lives on disk.
# On the Claude admin VM, an unlock window hands out a token that expires
# with it (TF_VAR_proxmox_api_token, docs/CLAUDE-ADMIN.md), used instead.
variable "proxmox_api_token" {
  description = "A Proxmox API token to use instead of proxmox/api-token from Bitwarden. Set only by the Claude admin VM's unlock window."
  type        = string
  default     = ""
  sensitive   = true
}

provider "proxmox" {
  api_token = var.proxmox_api_token != "" ? var.proxmox_api_token : data.bitwarden-secrets_secret.proxmox_api_token.value

  # Some actions (disk image imports, snippets) need SSH to the node.
  # It goes over Tailscale by default (proxmox_ssh_address); set it to the
  # LAN address if Tailscale is down.
  ssh {
    agent    = true
    username = "root"
    node {
      name    = var.node_name
      address = var.proxmox_ssh_address
    }
  }
}
