# Bitwarden Secrets Manager is the only secrets store.
# access_token and organization_id come from BW_ACCESS_TOKEN and
# BW_ORGANIZATION_ID (see ../.env.example). EU accounts also set
# BW_API_URL / BW_IDENTITY_URL.
provider "bitwarden-secrets" {}

# Endpoint comes from PROXMOX_VE_ENDPOINT. The API token is read from
# Bitwarden (secret "proxmox/api-token"), so nothing secret lives on disk.
provider "proxmox" {
  api_token = data.bitwarden-secrets_secret.proxmox_api_token.value

  # Some actions (disk image imports, snippets) need SSH to the node.
  ssh {
    agent    = true
    username = "root"
  }
}
