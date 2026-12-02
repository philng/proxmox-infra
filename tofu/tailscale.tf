# Tailnet access policy, managed as code. This REPLACES the whole policy file
# in the Tailscale admin console; edit it here, not there.
#
# Rules:
#   - Default deny: only what's granted below is allowed.
#   - You (tailscale_owner) can reach your own devices and the homelab.
#   - Nothing tagged tag:homelab (the node, LXCs, VMs) is a source anywhere,
#     so the homelab can't reach your computers or each other over Tailscale.
#   - Only you can use Tailscale SSH into the homelab.
#   - The tests block is checked by Tailscale on every update; a policy that
#     breaks these promises is rejected.
#
# Credentials: an OAuth client with the "policy_file" scope, stored in
# Bitwarden as tailscale/oauth-client-id and tailscale/oauth-client-secret.

variable "tailscale_owner" {
  description = "Your Tailscale login, e.g. philng@github or you@gmail.com (admin console > Users)"
  type        = string
  default     = "philng@github"
}

variable "homelab_ports" {
  description = "Ports you can reach on tag:homelab machines"
  type        = list(string)
  default = [
    "tcp:22",   # SSH / Tailscale SSH
    "tcp:8006", # Proxmox web UI
    "tcp:8123", # Home Assistant
    "tcp:80",   # AdGuard / web UIs
    "tcp:443",
    "tcp:3000", # AdGuard setup UI
    "tcp:53",   # AdGuard DNS
    "udp:53",
    "tcp:445", # fileserver (SMB)
  ]
}

data "bitwarden-secrets_secret" "tailscale_oauth_client_id" {
  id = local.bw_secret_ids["tailscale/oauth-client-id"]
}

data "bitwarden-secrets_secret" "tailscale_oauth_client_secret" {
  id = local.bw_secret_ids["tailscale/oauth-client-secret"]
}

provider "tailscale" {
  oauth_client_id     = data.bitwarden-secrets_secret.tailscale_oauth_client_id.value
  oauth_client_secret = data.bitwarden-secrets_secret.tailscale_oauth_client_secret.value
  scopes              = ["policy_file"]
  tailnet             = "-" # the tailnet the OAuth client belongs to
}

locals {
  me      = var.tailscale_owner
  homelab = "tag:homelab"

  tailnet_policy = {
    tagOwners = {
      (local.homelab) = [local.me]
    }

    # Grants are allow-only: anything not listed is denied.
    grants = [
      # Your own devices can talk to each other.
      { src = [local.me], dst = ["autogroup:self"], ip = ["*"] },
      # You can reach the homelab on the listed ports.
      { src = [local.me], dst = [local.homelab], ip = var.homelab_ports },
      # No grant has tag:homelab as a source.
    ]

    ssh = [
      {
        # "accept", not "check": Ansible can't do browser re-auth.
        action = "accept"
        src    = [local.me]
        dst    = [local.homelab]
        users  = ["root", "autogroup:nonroot"]
      },
    ]

    tests = [
      {
        src    = local.me
        accept = ["${local.homelab}:22", "${local.homelab}:8006", "${local.homelab}:8123"]
      },
      {
        # The homelab can't reach your devices...
        src  = local.homelab
        deny = ["${local.me}:22", "${local.me}:445", "${local.me}:3389", "${local.me}:5900", "${local.me}:443"]
      },
      {
        # ...or other homelab machines.
        src  = local.homelab
        deny = ["${local.homelab}:22", "${local.homelab}:8006", "${local.homelab}:445", "${local.homelab}:8123"]
      },
    ]

    sshTests = [
      {
        src    = local.me
        dst    = [local.homelab]
        accept = ["root"]
      },
    ]
  }
}

resource "tailscale_acl" "policy" {
  acl                        = jsonencode(local.tailnet_policy)
  overwrite_existing_content = true
  reset_acl_on_destroy       = false
}
