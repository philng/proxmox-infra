# Endpoint and API token come from PROXMOX_VE_ENDPOINT / PROXMOX_VE_API_TOKEN
# (see ../.env.example), so nothing secret lives in this file.
provider "proxmox" {
  # Some actions (uploading snippets / cloud-init files) need SSH to the node.
  ssh {
    agent    = true
    username = "root"
  }
}
