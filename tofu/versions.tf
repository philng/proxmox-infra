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
  }

  # Optional: encrypt state at rest (OpenTofu-only feature).
  # Uncomment and set TF_VAR_state_passphrase before first apply.
  #
  # encryption {
  #   key_provider "pbkdf2" "main" {
  #     passphrase = var.state_passphrase
  #   }
  #   method "aes_gcm" "main" {
  #     keys = key_provider.pbkdf2.main
  #   }
  #   state {
  #     method = method.aes_gcm.main
  #   }
  # }
}
