# Everything secret lives in the Bitwarden Secrets Manager project below.
# Secrets are found by their name (key), so no IDs need copying around.
#
# Created by hand once (docs/BITWARDEN.md):
#   proxmox/api-token        user@realm!token=uuid for the bpg provider
#   tofu/state-passphrase    encrypts state (read by scripts/load-secrets.sh)
#   tailscale/oauth-client-id, tailscale/oauth-client-secret
#                            manage the tailnet policy (tailscale.tf)
#   haos/backup-encryption-key  Home Assistant's backup key (docs/HAOS.md)
#   haos/home-location, haos/api-token  optional, for playbooks/haos.yml
#   machine-setup/ghcr-token  pulls machine-setup's private image (fedora.yml)
#   tandoor/fdc-api-key      optional, USDA FoodData Central key (docs/TANDOOR.md)
#   speediance/email, speediance/password  Speediance sign-in for speediance-mcp (docs/WORKOUT.md)
#   speediance/coaching-import  coaching memory to import (JSON), saved by workout-setup.sh
#   claude/node-public-key, claude/root-window-public-key, claude/unlock-keys,
#   claude/window-bws-token, claude/window-drive-backup-token
#                            the Claude admin VM's gate (playbooks/claude-gate.yml)
#
# Created and rotated by tofu (credentials.tf):
#   guest/<name>/password, guest/<name>/ssh-private-key, guest/<name>/ssh-public-key
#   pve/root-password, haos/owner-password, adguard/admin-password,
#   samba/<name>/password, haos/user/<name>/password,
#   tandoor/admin-password, tandoor/db-password, tandoor/secret-key
# Created by tofu (tailscale.tf):
#   tailscale/auth-key       joins machines to the tailnet (Ansible)

variable "bitwarden_project" {
  description = "Name of the Bitwarden Secrets Manager project that holds this repo's secrets"
  type        = string
  default     = "proxmox-infra"
}

data "bitwarden-secrets_projects" "all" {}
data "bitwarden-secrets_list_secrets" "all" {}

locals {
  bw_project_ids = [for p in data.bitwarden-secrets_projects.all.projects : p.id if p.name == var.bitwarden_project]
  bw_project_id  = one(local.bw_project_ids)
  # Tolerates duplicate keys (first one wins) instead of failing the plan.
  bw_secret_id_lists = { for s in data.bitwarden-secrets_list_secrets.all.secrets : s.key => s.id... }
  bw_secret_ids      = { for k, ids in local.bw_secret_id_lists : k => ids[0] }
}

check "bitwarden_project_exists" {
  assert {
    condition     = length(local.bw_project_ids) == 1
    error_message = "Bitwarden project \"${var.bitwarden_project}\" not found, or the machine account can't see it. See docs/BITWARDEN.md."
  }
}

data "bitwarden-secrets_secret" "proxmox_api_token" {
  id = local.bw_secret_ids["proxmox/api-token"]
}
