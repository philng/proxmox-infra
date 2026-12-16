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
# Credentials: an OAuth trust credential (Settings > Trust credentials) stored in Bitwarden as
# tailscale/oauth-client-id and tailscale/oauth-client-secret, with scopes
#   policy_file             always
#   auth_keys (tag:homelab) and dns   when tailscale_manage_keys_and_dns = true
#   devices:core (tag:pve), auth_keys (tag:pve) and feature_settings
#                                     when tailscale_harden = true

# Your login is personal, so it isn't in git: scripts/setup-bitwarden.sh reads
# it from the Tailscale app and saves it to .env as TF_VAR_tailscale_owner. The policy only lets this login
# in, so a wrong value cuts off your own devices; tofu refuses to write the
# policy without one.
variable "tailscale_owner" {
  description = "Your Tailscale login exactly as admin console > Users shows it, e.g. you@gmail.com or name@github. Set TF_VAR_tailscale_owner in .env."
  type        = string
  default     = ""
}

variable "tailscale_manage_keys_and_dns" {
  description = "Let tofu turn on MagicDNS and create the tag:homelab auth key (stored in Bitwarden as tailscale/auth-key). Needs the auth_keys and dns scopes on the OAuth client."
  type        = bool
  default     = true
}

# --- Hardened node (docs/TAILSCALE.md#hardening-the-node) -------------------
# Off until you've made the new OAuth credential and turned it on with
# scripts/env-set.sh TF_VAR_tailscale_harden true.
variable "tailscale_harden" {
  description = "Move the node to tag:pve (only the listed devices reach it), and turn on device approval and 90-day key expiry."
  type        = bool
  default     = false
}

variable "tailscale_pve_hostname" {
  description = "The node's short name on the tailnet."
  type        = string
  default     = "pve"
}

# Device names are home-specific, so they live in .env, not git.
# setup-bitwarden.sh starts both lists with this computer's name.
variable "tailscale_pve_ssh_devices" {
  description = "Comma-separated tailnet names of your devices that may SSH to the node (your computer, and the phone that taps Unlock Claude). TF_VAR_tailscale_pve_ssh_devices in .env."
  type        = string
  default     = ""
}

variable "tailscale_pve_web_devices" {
  description = "Comma-separated tailnet names of your devices that may open the Proxmox web UI (8006). TF_VAR_tailscale_pve_web_devices in .env."
  type        = string
  default     = ""
}

variable "homelab_ports" {
  description = "Ports you can reach on tag:homelab machines. File sharing (SMB, NFS) is LAN-only and refused here."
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
    # No SMB (139, 445) or NFS (111, 2049): the fileserver is LAN-only.
  ]

  validation {
    condition     = length(setintersection(toset(var.homelab_ports), toset(["tcp:139", "tcp:445", "tcp:111", "udp:111", "tcp:2049", "udp:2049"]))) == 0
    error_message = "File sharing stays on the LAN: don't open SMB (139, 445) or NFS (111, 2049) over Tailscale."
  }
}

# Everything Tailscale waits until the OAuth client is in Bitwarden, so the
# first run (importing guests over the LAN) works before Tailscale exists.
locals {
  tailscale_ready = alltrue([
    for k in ["tailscale/oauth-client-id", "tailscale/oauth-client-secret"] : contains(keys(local.bw_secret_ids), k)
  ])
  tailscale_manage = local.tailscale_ready && var.tailscale_manage_keys_and_dns
  tailscale_harden = local.tailscale_ready && var.tailscale_harden

  pve_ssh_devices = compact([for d in split(",", var.tailscale_pve_ssh_devices) : trimspace(d)])
  pve_web_devices = compact([for d in split(",", var.tailscale_pve_web_devices) : trimspace(d)])
}

# The devices allowed in, looked up by name so their addresses stay out of git.
data "tailscale_device" "pve_client" {
  for_each = local.tailscale_harden ? toset(concat(local.pve_ssh_devices, local.pve_web_devices)) : toset([])
  hostname = each.value
}

data "tailscale_device" "pve" {
  count    = local.tailscale_harden ? 1 : 0
  hostname = var.tailscale_pve_hostname
}

data "bitwarden-secrets_secret" "tailscale_oauth_client_id" {
  count = local.tailscale_ready ? 1 : 0
  id    = local.bw_secret_ids["tailscale/oauth-client-id"]
}

data "bitwarden-secrets_secret" "tailscale_oauth_client_secret" {
  count = local.tailscale_ready ? 1 : 0
  id    = local.bw_secret_ids["tailscale/oauth-client-secret"]
}

# Placeholder credentials while not ready: no Tailscale resource exists then,
# so the provider never calls the API.
provider "tailscale" {
  oauth_client_id     = local.tailscale_ready ? data.bitwarden-secrets_secret.tailscale_oauth_client_id[0].value : "not-configured"
  oauth_client_secret = local.tailscale_ready ? data.bitwarden-secrets_secret.tailscale_oauth_client_secret[0].value : "not-configured"
  # No scopes listed: the token gets whatever the credential was granted
  # (policy file plus its prerequisites, DNS, auth keys).
  tailnet = "-" # the tailnet the OAuth client belongs to
}

locals {
  me      = var.tailscale_owner
  homelab = "tag:homelab"
  pve     = "tag:pve"

  pve_ssh_ips = distinct(flatten([for d in local.pve_ssh_devices : try(data.tailscale_device.pve_client[d].addresses, [])]))
  pve_web_ips = distinct(flatten([for d in local.pve_web_devices : try(data.tailscale_device.pve_client[d].addresses, [])]))

  tailnet_policy = {
    tagOwners = {
      (local.homelab) = [local.me]
      # The node, once hardened: only the devices listed in .env reach it.
      (local.pve) = [local.me]
    }

    # Grants are allow-only: anything not listed is denied.
    grants = concat(
      [
        # Your own devices can talk to each other.
        { src = [local.me], dst = ["autogroup:self"], ip = ["*"] },
        # You can reach the homelab on the listed ports.
        { src = [local.me], dst = [local.homelab], ip = var.homelab_ports },
      ],
      # The hardened node: SSH from the listed devices, the web UI from the
      # web list. Nothing else reaches tag:pve, not even your other devices.
      length(local.pve_ssh_ips) > 0 ? [{ src = local.pve_ssh_ips, dst = [local.pve], ip = ["tcp:22"] }] : [],
      length(local.pve_web_ips) > 0 ? [{ src = local.pve_web_ips, dst = [local.pve], ip = ["tcp:8006"] }] : [],
      # No grant has tag:homelab or tag:pve as a source.
    )

    ssh = [
      {
        # "accept", not "check": Ansible can't do browser re-auth.
        action = "accept"
        src    = [local.me]
        dst    = [local.homelab]
        # root, and your own login (admin_user, ansible/inventory/group_vars/all/users.yml).
        users = ["root", local.admin_user]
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
        # File sharing is LAN-only: not even you reach SMB or NFS over Tailscale.
        src  = local.me
        deny = ["${local.homelab}:139", "${local.homelab}:445", "${local.homelab}:111", "${local.homelab}:2049"]
      },
      {
        # ...or other homelab machines, or the node.
        src  = local.homelab
        deny = ["${local.homelab}:22", "${local.homelab}:8006", "${local.homelab}:445", "${local.homelab}:8123", "${local.pve}:22", "${local.pve}:8006"]
      },
    ]

    sshTests = [
      {
        src    = local.me
        dst    = [local.homelab]
        accept = ["root", local.admin_user]
        deny   = ["nobody"]
      },
    ]
  }
}

resource "tailscale_acl" "policy" {
  count                      = local.tailscale_ready ? 1 : 0
  acl                        = jsonencode(local.tailnet_policy)
  overwrite_existing_content = true
  reset_acl_on_destroy       = false

  lifecycle {
    precondition {
      condition     = can(regex("^[^@\\s]+@[^@\\s]+$", var.tailscale_owner))
      error_message = "TF_VAR_tailscale_owner isn't set. Run scripts/setup-bitwarden.sh: it reads your login from the Tailscale app and saves it to .env. The policy only lets that login in."
    }
  }
}

# --- MagicDNS and the auth key (tailscale_manage_keys_and_dns) --------------

resource "tailscale_dns_preferences" "this" {
  count     = local.tailscale_manage ? 1 : 0
  magic_dns = true
}

# Reusable, pre-approved, tagged key for joining homelab machines. Tagged
# machines don't expire; only this key does, and the next apply after it
# expires makes a new one and updates Bitwarden. Once hardened it also carries
# tag:pve, so a rebuilt node joins straight into it.
resource "tailscale_tailnet_key" "homelab" {
  count               = local.tailscale_manage ? 1 : 0
  description         = "proxmox-infra homelab"
  reusable            = true
  ephemeral           = false
  preauthorized       = true
  tags                = local.tailscale_harden ? [local.homelab, local.pve] : [local.homelab]
  expiry              = 7776000 # 90 days
  recreate_if_invalid = "always"

  # The tag has to exist in the policy before a key can use it.
  depends_on = [tailscale_acl.policy]
}

resource "bitwarden-secrets_secret" "tailscale_auth_key" {
  count      = local.tailscale_manage ? 1 : 0
  key        = "tailscale/auth-key"
  value      = tailscale_tailnet_key.homelab[0].key
  project_id = local.bw_project_id
  note       = "Joins homelab machines to the tailnet (tag:homelab). ${local.managed_note}"
}

# The policy used to be a single resource; keep existing state.
moved {
  from = tailscale_acl.policy
  to   = tailscale_acl.policy[0]
}

# --- Hardened node ------------------------------------------------------------

# Retag the node from tag:homelab to tag:pve. The grants above then let only
# the listed devices in, and the Tailscale SSH rule (tag:homelab) no longer
# covers it. Ansible turns Tailscale SSH off on the node to match, so logins
# go through sshd and its authorized_keys (docs/TAILSCALE.md).
resource "tailscale_device_tags" "pve" {
  count     = local.tailscale_harden ? 1 : 0
  device_id = data.tailscale_device.pve[0].node_id
  tags      = [local.pve]

  # The tag and its grants have to exist first, or the node is cut off.
  depends_on = [tailscale_acl.policy]

  lifecycle {
    precondition {
      condition     = length(local.pve_ssh_ips) > 0
      error_message = "No device may SSH to the node yet. Run scripts/setup-bitwarden.sh (it adds this computer), or scripts/env-set.sh TF_VAR_tailscale_pve_ssh_devices \"mac,phone\" with your devices' tailnet names."
    }
  }
}

# New devices need your approval, and personal devices re-authenticate every
# 90 days. Tagged machines (the homelab) don't expire.
resource "tailscale_tailnet_settings" "this" {
  count                     = local.tailscale_harden ? 1 : 0
  devices_approval_on       = true
  devices_key_duration_days = 90
}
