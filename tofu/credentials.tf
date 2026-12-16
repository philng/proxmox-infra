# Per-guest and host credentials. Tofu generates them and stores them in
# Bitwarden; ansible/playbooks/rotate-credentials.yml sets them on the
# machines (on demand). Nothing here touches Proxmox itself.
#
# To rotate one, bump its number in credential_rotation, e.g.
#   credential_rotation = { fileserver = 1, pve-root = 1 }
# then apply and run the rotation playbook.

variable "guest_credentials" {
  description = "Guests that get their own root password and SSH key. fedora joins automatically when fedora_enabled is true."
  type        = set(string)
  default     = ["fileserver", "adguard", "tandoor", "workout"]
}

variable "credential_rotation" {
  description = "Bump a guest's (or \"pve-root\"/\"haos-owner\"/\"haos-<user>\"/\"admin-user\") number to generate new credentials"
  type        = map(number)
  default     = {}
}

locals {
  # The Fedora VM gets its credentials once it's turned on (tofu/fedora.tf).
  guest_credentials = setunion(var.guest_credentials, var.fedora_enabled ? ["fedora"] : [])
  managed_note      = "Managed by OpenTofu (proxmox-infra). Don't edit here: bump credential_rotation instead."
}

# --- Guests -----------------------------------------------------------------

resource "random_password" "guest" {
  for_each         = local.guest_credentials
  length           = 32
  override_special = "-_.,:+=@%"
  keepers = {
    rotation = lookup(var.credential_rotation, each.key, 0)
  }
}

resource "tls_private_key" "guest" {
  for_each  = local.guest_credentials
  algorithm = "ED25519"

  lifecycle {
    replace_triggered_by = [random_password.guest[each.key]]
  }
}

resource "bitwarden-secrets_secret" "guest_password" {
  for_each   = local.guest_credentials
  key        = "guest/${each.key}/password"
  value      = random_password.guest[each.key].result
  project_id = local.bw_project_id
  note       = "Root password for ${each.key}. ${local.managed_note}"
}

resource "bitwarden-secrets_secret" "guest_ssh_private_key" {
  for_each   = local.guest_credentials
  key        = "guest/${each.key}/ssh-private-key"
  value      = tls_private_key.guest[each.key].private_key_openssh
  project_id = local.bw_project_id
  note       = "SSH login key for root@${each.key}. ${local.managed_note}"
}

resource "bitwarden-secrets_secret" "guest_ssh_public_key" {
  for_each   = local.guest_credentials
  key        = "guest/${each.key}/ssh-public-key"
  value      = trimspace(tls_private_key.guest[each.key].public_key_openssh)
  project_id = local.bw_project_id
  note       = "Public half of guest/${each.key}/ssh-private-key. ${local.managed_note}"
}

# --- Proxmox host root@pam (web UI, console, SSH) ---------------------------

resource "random_password" "pve_root" {
  length           = 32
  override_special = "-_.,:+=@%"
  keepers = {
    rotation = lookup(var.credential_rotation, "pve-root", 0)
  }
}

resource "bitwarden-secrets_secret" "pve_root_password" {
  key        = "pve/root-password"
  value      = random_password.pve_root.result
  project_id = local.bw_project_id
  note       = "root@pam on the Proxmox node (web UI, console). ${local.managed_note}"
}

# --- Your login (admin_user) -------------------------------------------------
# Same name everywhere; the name lives in ansible/inventory/group_vars/all/users.yml.
# playbooks/users.yml sets this password on the host and every guest (sudo,
# console). Rotate with credential_rotation = { admin-user = 1 }.

locals {
  admin_user = yamldecode(file("${path.module}/../ansible/inventory/group_vars/all/users.yml")).admin_user
}

resource "random_password" "admin_user" {
  length           = 32
  override_special = "-_.,:+=@%"
  keepers = {
    rotation = lookup(var.credential_rotation, "admin-user", 0)
  }
}

resource "bitwarden-secrets_secret" "admin_user_password" {
  key        = "user/${local.admin_user}/password"
  value      = random_password.admin_user.result
  project_id = local.bw_project_id
  note       = "${local.admin_user}'s password on the Proxmox host and every guest (sudo, console). ${local.managed_note}"
}

# --- Home Assistant OS ------------------------------------------------------
# HAOS has no cloud-init. ansible/playbooks/haos.yml creates the owner account
# with this password through Home Assistant's onboarding API.

resource "random_password" "haos_owner" {
  length           = 32
  override_special = "-_.,:+=@%"
  keepers = {
    rotation = lookup(var.credential_rotation, "haos-owner", 0)
  }
}

resource "bitwarden-secrets_secret" "haos_owner_password" {
  key        = "haos/owner-password"
  value      = random_password.haos_owner.result
  project_id = local.bw_project_id
  note       = "Home Assistant owner account (set by ansible/playbooks/haos.yml). ${local.managed_note}"
}

# Extra Home Assistant accounts: haos_users in
# ansible/inventory/group_vars/proxmox/haos.yml (local.haos, from haos.tf).
# Rotate one with credential_rotation = { "haos-<username>" = 1 }.
locals {
  haos_users = toset([for u in try(coalescelist(local.haos.haos_users, []), []) : u.username])
}

resource "random_password" "haos_user" {
  for_each         = local.haos_users
  length           = 24
  override_special = "-_.,:+=@%"
  keepers = {
    rotation = lookup(var.credential_rotation, "haos-${each.key}", 0)
  }
}

resource "bitwarden-secrets_secret" "haos_user_password" {
  for_each   = local.haos_users
  key        = "haos/user/${each.key}/password"
  value      = random_password.haos_user[each.key].result
  project_id = local.bw_project_id
  note       = "Home Assistant login for ${each.key} (set by ansible/playbooks/haos.yml). ${local.managed_note}"
}

# --- Samba users on the fileserver -----------------------------------------
# The list lives in ansible/inventory/host_vars/fileserver/samba.yml (started
# by app-config-pull.yml). Ansible only sets these passwords for users that
# aren't in Samba yet, unless you pass -e samba_set_passwords=true.
# Rotate one with credential_rotation = { "samba-<name>" = 1 }.

locals {
  samba_vars_file = "${path.module}/../ansible/inventory/host_vars/fileserver/samba.yml"

  samba_vars = fileexists(local.samba_vars_file) ? try(yamldecode(file(local.samba_vars_file)), null) : null

  samba_users = try(toset(coalescelist(local.samba_vars.samba_users, [])), toset([]))

  # Users moved to samba_users_absent lose their Bitwarden password on the
  # next apply. scripts/check-plan.sh allows deleting exactly these secrets
  # (it reads the output below) and still refuses any other delete.
  samba_users_retired = try(toset(coalescelist(local.samba_vars.samba_users_absent, [])), toset([]))
}

output "samba_users_retired" {
  description = "Samba users whose Bitwarden password the apply may delete (samba_users_absent)"
  value       = sort(tolist(setsubtract(local.samba_users_retired, local.samba_users)))
}

resource "random_password" "samba" {
  for_each         = local.samba_users
  length           = 24
  override_special = "-_.,:+=@%"
  keepers = {
    rotation = lookup(var.credential_rotation, "samba-${each.key}", 0)
  }
}

resource "bitwarden-secrets_secret" "samba_password" {
  for_each   = local.samba_users
  key        = "samba/${each.key}/password"
  value      = random_password.samba[each.key].result
  project_id = local.bw_project_id
  note       = "Samba (file share) password for ${each.key} on the fileserver. ${local.managed_note}"
}

# --- AdGuard Home dashboard login --------------------------------------------
# app-config.yml writes its bcrypt hash into AdGuardHome.yaml; the password
# itself never reaches git. Rotate with credential_rotation = { adguard-admin = 1 }.

resource "random_password" "adguard_admin" {
  length           = 32
  override_special = "-_.,:+=@%"
  keepers = {
    rotation = lookup(var.credential_rotation, "adguard-admin", 0)
  }
}

resource "bitwarden-secrets_secret" "adguard_admin_password" {
  key        = "adguard/admin-password"
  value      = random_password.adguard_admin.result
  project_id = local.bw_project_id
  note       = "AdGuard Home dashboard login (set by ansible/playbooks/app-config.yml). ${local.managed_note}"
}

# --- Tandoor Recipes (CT 102) ------------------------------------------------
# ansible/playbooks/tandoor.yml puts these in Tandoor's settings file inside the
# container (mode 0600) and makes the admin login with the password. Rotate
# with credential_rotation = { tandoor-admin = 1 } (or tandoor-db,
# tandoor-secret-key), then run playbooks/tandoor.yml. A new secret key logs
# everyone out; nothing else is lost.

resource "random_password" "tandoor" {
  for_each         = toset(["admin", "db", "secret-key"])
  length           = each.key == "secret-key" ? 64 : 32
  override_special = "-_.,:+=@%"
  keepers = {
    rotation = lookup(var.credential_rotation, "tandoor-${each.key}", 0)
  }
}

resource "bitwarden-secrets_secret" "tandoor_admin_password" {
  key        = "tandoor/admin-password"
  value      = random_password.tandoor["admin"].result
  project_id = local.bw_project_id
  note       = "Tandoor Recipes login for ${local.admin_user} (set by ansible/playbooks/tandoor.yml). ${local.managed_note}"
}

resource "bitwarden-secrets_secret" "tandoor_db_password" {
  key        = "tandoor/db-password"
  value      = random_password.tandoor["db"].result
  project_id = local.bw_project_id
  note       = "PostgreSQL password Tandoor uses inside CT 102 (ansible/playbooks/tandoor.yml). ${local.managed_note}"
}

resource "bitwarden-secrets_secret" "tandoor_secret_key" {
  key        = "tandoor/secret-key"
  value      = random_password.tandoor["secret-key"].result
  project_id = local.bw_project_id
  note       = "Tandoor's Django SECRET_KEY (ansible/playbooks/tandoor.yml). ${local.managed_note}"
}

# --- Secret IDs for Ansible -------------------------------------------------
# Ansible's Bitwarden lookup only takes secret IDs, so tofu writes them out.
# IDs aren't secret, but the file is environment-specific, so it's git-ignored.

resource "local_file" "ansible_bitwarden_ids" {
  filename        = "${path.module}/../ansible/inventory/group_vars/all/bitwarden_ids.yml"
  file_permission = "0644"
  content = join("", [
    "# Generated by OpenTofu (tofu/credentials.tf). Do not edit.\n",
    yamlencode({
      bitwarden_ids = merge(
        {
          for g in local.guest_credentials : g => {
            password        = bitwarden-secrets_secret.guest_password[g].id
            ssh_private_key = bitwarden-secrets_secret.guest_ssh_private_key[g].id
            ssh_public_key  = bitwarden-secrets_secret.guest_ssh_public_key[g].id
          }
        },
        {
          pve-root      = { password = bitwarden-secrets_secret.pve_root_password.id }
          adguard_admin = { password = bitwarden-secrets_secret.adguard_admin_password.id }
          admin_user    = { password = bitwarden-secrets_secret.admin_user_password.id }

          haos = {
            owner_password = bitwarden-secrets_secret.haos_owner_password.id
            users = {
              for u in local.haos_users : u => { password = bitwarden-secrets_secret.haos_user_password[u].id }
            }
            # Optional, saved by scripts/setup-bitwarden.sh (docs/HAOS.md).
            api_token     = lookup(local.bw_secret_ids, "haos/api-token", null)
            home_location = lookup(local.bw_secret_ids, "haos/home-location", null)
          }

          # Saved by scripts/setup-bitwarden.sh (playbooks/fedora.yml).
          machine_setup = {
            ghcr_token = lookup(local.bw_secret_ids, "machine-setup/ghcr-token", null)
          }

          tandoor = {
            admin_password = bitwarden-secrets_secret.tandoor_admin_password.id
            db_password    = bitwarden-secrets_secret.tandoor_db_password.id
            secret_key     = bitwarden-secrets_secret.tandoor_secret_key.id
            # Optional, saved by scripts/setup-bitwarden.sh (docs/TANDOOR.md).
            fdc_api_key = lookup(local.bw_secret_ids, "tandoor/fdc-api-key", null)
          }

          # Saved by scripts/setup-bitwarden.sh or scripts/workout-setup.sh
          # (playbooks/workout.yml signs speediance-mcp in with them).
          speediance = {
            email    = lookup(local.bw_secret_ids, "speediance/email", null)
            password = lookup(local.bw_secret_ids, "speediance/password", null)
            # Coaching memory to import (the GM Manager export), saved by workout-setup.sh.
            coaching_import = lookup(local.bw_secret_ids, "speediance/coaching-import", null)
          }

          # The Claude admin VM's gate on the node (playbooks/claude-gate.yml),
          # saved by scripts/claude-admin-setup.sh. Public keys, and what a
          # window hands out.
          claude = {
            node_public_key           = lookup(local.bw_secret_ids, "claude/node-public-key", null)
            root_window_public_key    = lookup(local.bw_secret_ids, "claude/root-window-public-key", null)
            unlock_keys               = lookup(local.bw_secret_ids, "claude/unlock-keys", null)
            state_passphrase          = lookup(local.bw_secret_ids, "tofu/state-passphrase", null)
            window_bws_token          = lookup(local.bw_secret_ids, "claude/window-bws-token", null)
            window_drive_backup_token = lookup(local.bw_secret_ids, "claude/window-drive-backup-token", null)
          }

          samba = {
            for u in local.samba_users : u => { password = bitwarden-secrets_secret.samba_password[u].id }
          }
          # Made by tofu (tailscale.tf), or by you if tailscale_manage_keys_and_dns = false.
          tailscale = {
            auth_key = (local.tailscale_manage
              ? bitwarden-secrets_secret.tailscale_auth_key[0].id
            : lookup(local.bw_secret_ids, "tailscale/auth-key", null))
          }
        },
      )
    }),
  ])
}
