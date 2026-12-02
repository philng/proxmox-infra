terraform {
  required_version = ">= 1.8.0"

  required_providers {
    proxmox = {
      source = "bpg/proxmox"
      # Pre-1.0 provider: minor releases can break things, so allow patch
      # releases only (~> 0.107.0 means >= 0.107.0, < 0.108.0). Bump on
      # purpose and re-run the plan check. The lock file
      # (.terraform.lock.hcl, commit it) pins the exact version you tested.
      version = "~> 0.107.0"
    }
    # Bitwarden's official Secrets Manager provider (published on the
    # HashiCorp registry, so the full address is needed).
    bitwarden-secrets = {
      source  = "registry.terraform.io/bitwarden/bitwarden-secrets"
      version = "~> 1.0"
    }
    tailscale = {
      source  = "tailscale/tailscale"
      version = "~> 0.30.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }

  # State and plan files hold generated passwords and SSH keys, so they are
  # always encrypted. The passphrase lives in Bitwarden (tofu/state-passphrase)
  # and `source scripts/load-secrets.sh` exports it as TF_VAR_state_passphrase.
  encryption {
    key_provider "pbkdf2" "main" {
      passphrase = var.state_passphrase
    }
    method "aes_gcm" "main" {
      keys = key_provider.pbkdf2.main
    }
    state {
      method   = method.aes_gcm.main
      enforced = true
    }
    plan {
      method   = method.aes_gcm.main
      enforced = true
    }
  }
}
