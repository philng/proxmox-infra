#!/usr/bin/env bash
# shellcheck disable=SC2317,SC2153  # sourced script; BWS_ACCESS_TOKEN comes from .env
# Source this, don't run it:   source scripts/load-secrets.sh
#
# Loads .env (only the Bitwarden access token lives there), then pulls the
# state passphrase from Bitwarden. Needs bws-kit (scripts/bootstrap.sh).
#   - tofu reads BW_ACCESS_TOKEN / BW_ORGANIZATION_ID and gets the Proxmox
#     API token itself from Bitwarden.
#   - Ansible's bitwarden.secrets lookup reads BWS_ACCESS_TOKEN.

# Find the repo from this file's own path. BASH_SOURCE is bash-only; zsh
# (the macOS default shell) needs ${(%):-%x}. Fall back to git, then cwd.
if [ -n "${ZSH_VERSION:-}" ]; then
  # shellcheck disable=SC2296  # zsh-only expansion, never run by bash
  _src="${(%):-%x}"
else
  _src="${BASH_SOURCE[0]:-}"
fi
if [ -n "$_src" ] && [ -f "$(dirname "$_src")/load-secrets.sh" ]; then
  _repo="$(cd "$(dirname "$_src")/.." && pwd)"
else
  _repo="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
fi
unset _src
if [[ ! -f "$_repo/.env" ]]; then
  echo "No .env in $_repo. Run scripts/setup-bitwarden.sh (or copy .env.example)." >&2
  return 1 2>/dev/null || exit 1
fi
set -a
# shellcheck disable=SC1091
source "$_repo/.env"
set +a
export BW_ACCESS_TOKEN="$BWS_ACCESS_TOKEN"
# bws-kit reads and saves this repo's token in .env (also set in mise.toml).
export BWS_KIT_SERVICE=proxmox-infra BWS_KIT_ENV_FILE="$_repo/.env"
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$PATH:$HOME/.local/bin" ;; esac
# macOS: keeps Ansible's workers alive when they use the Bitwarden lookup
# (also set in mise.toml, for shells without the mise hook).
[[ "$(uname -s)" == Darwin ]] && export OBJC_DISABLE_INITIALIZE_FORK_SAFETY=YES

# The tofu provider has no default endpoints. US cloud unless .env says EU
# (scripts/setup-bitwarden.sh --eu sets BWS_SERVER_URL to bitwarden.eu).
case "${BWS_SERVER_URL:-}" in
  *bitwarden.eu*) _bw_domain=bitwarden.eu ;;
  *) _bw_domain=bitwarden.com ;;
esac
export BW_API_URL="${BW_API_URL:-https://api.$_bw_domain}"
# BW_IDENTITY_URL was the name older versions of this repo used.
export BW_IDENTITY_API_URL="${BW_IDENTITY_API_URL:-${BW_IDENTITY_URL:-https://identity.$_bw_domain}}"
unset _bw_domain

if ! command -v bws-kit >/dev/null || ! command -v bws >/dev/null; then
  echo "bws-kit not found. Run scripts/bootstrap.sh (docs/BITWARDEN.md)." >&2
  return 1 2>/dev/null || exit 1
fi

TF_VAR_state_passphrase="$(bws-kit get tofu/state-passphrase -p proxmox-infra 2>/dev/null)"
if [[ -z "$TF_VAR_state_passphrase" ]]; then
  echo "Secret tofu/state-passphrase not found in Bitwarden (docs/BITWARDEN.md)." >&2
  return 1 2>/dev/null || exit 1
fi
export TF_VAR_state_passphrase
echo "Bitwarden secrets loaded."
unset _repo
