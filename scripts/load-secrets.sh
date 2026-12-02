#!/usr/bin/env bash
# shellcheck disable=SC2317,SC2153  # sourced script; BWS_ACCESS_TOKEN comes from .env
# Source this, don't run it:   source scripts/load-secrets.sh
#
# Loads .env (only the Bitwarden access token lives there), then pulls the
# state passphrase from Bitwarden. Needs the `bws` CLI and jq.
#   - tofu reads BW_ACCESS_TOKEN / BW_ORGANIZATION_ID and gets the Proxmox
#     API token itself from Bitwarden.
#   - Ansible's bitwarden.secrets lookup reads BWS_ACCESS_TOKEN.

_repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ ! -f "$_repo/.env" ]]; then
  echo "No .env. Copy .env.example to .env first (docs/BITWARDEN.md)." >&2
  return 1 2>/dev/null || exit 1
fi
set -a
# shellcheck disable=SC1091
source "$_repo/.env"
set +a
export BW_ACCESS_TOKEN="$BWS_ACCESS_TOKEN"

if ! command -v bws >/dev/null || ! command -v jq >/dev/null; then
  echo "Install the bws CLI and jq (docs/BITWARDEN.md)." >&2
  return 1 2>/dev/null || exit 1
fi

TF_VAR_state_passphrase="$(bws secret list --output json \
  | jq -r '.[] | select(.key == "tofu/state-passphrase") | .value')"
if [[ -z "$TF_VAR_state_passphrase" ]]; then
  echo "Secret tofu/state-passphrase not found in Bitwarden (docs/BITWARDEN.md)." >&2
  return 1 2>/dev/null || exit 1
fi
export TF_VAR_state_passphrase
echo "Bitwarden secrets loaded."
unset _repo
