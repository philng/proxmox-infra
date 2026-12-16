#!/usr/bin/env bash
# Copies the browser logins in scripts/vault-logins.json from Secrets Manager
# into your own Bitwarden vault (Homelab folder), so the browser extension can
# autofill them, plus a secure note with the recovery keys (tofu's state
# passphrase), in case the Secrets Manager project is ever lost. Secrets
# Manager stays the source of truth: re-run this after a rotation.
#
#   scripts/vault-logins.sh              # create/update the items
#   scripts/vault-logins.sh --check      # show what would change, change nothing
#   scripts/vault-logins.sh --is-current # exit 0 if nothing changed since the last copy
#
# It's bws-kit vault-sync (github.com/philng/bws-kit) with this repo's two
# placeholders filled in: {admin_user} and {pve_lan}. It logs in with your
# personal API key (bitwarden/vault-client-id and -secret, which
# setup-bitwarden.sh asks for) and asks for your master password (or reads
# BW_PASSWORD). Items carry a "managed-by: proxmox-infra" field; one whose
# entry left vault-logins.json is offered for deletion (to the trash).
set -euo pipefail

case ${1:-} in
  "" | --check | --is-current) ;;
  -h | --help) sed -n '2,17p' "$0"; exit 0 ;;
  *) echo "unknown option: $1" >&2; exit 2 ;;
esac

repo="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck disable=SC1091 # scripts/lib/ask.sh
. "$repo/scripts/lib/ask.sh"
cd "$repo"
export PATH="$PATH:$HOME/.local/bin" BWS_KIT_SERVICE=proxmox-infra BWS_KIT_ENV_FILE="$repo/.env"
die() { echo "ERROR: $*" >&2; exit 1; }
command -v bws-kit >/dev/null || die "bws-kit not found. Run scripts/bootstrap.sh first."
[[ -f .env ]] || die "no .env. Run scripts/bootstrap.sh first."

yaml_value() { # $1 = key, $2.. = files; first plain "key: value" found
  local f v
  for f in "${@:2}"; do
    [[ -f "$f" ]] || continue
    v=$(sed -nE "s/^[[:space:]]*$1:[[:space:]]*\"?([^\"#[:space:]]+)\"?.*/\1/p" "$f" | head -1)
    [[ -n "$v" ]] && { printf '%s' "$v"; return 0; }
  done
}
admin_user=$(yaml_value admin_user ansible/inventory/group_vars/all/users.yml)
pve_lan=$(yaml_value pve_lan ansible/inventory/hosts.yml ansible/inventory/hosts.yml.example)
[[ -n "$admin_user" ]] || die "admin_user not found in ansible/inventory/group_vars/all/users.yml"
[[ -n "$pve_lan" ]] || die "pve_lan not found in ansible/inventory/hosts.yml"

# The master password is typed, or comes from BW_PASSWORD.
[[ "${1:-}" == --is-current || -n "${BW_PASSWORD:-}" ]] \
  || ask_person "your Bitwarden master password, for copying logins into your vault"
exec bws-kit vault-sync "$repo/scripts/vault-logins.json" \
  --var "admin_user=$admin_user" --var "pve_lan=$pve_lan" ${1:+"$1"}
