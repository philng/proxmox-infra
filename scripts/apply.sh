#!/usr/bin/env bash
# The whole safe-apply routine in one command:
#
#   source scripts/load-secrets.sh
#   scripts/apply.sh            # extra args go to tofu plan
#   scripts/apply.sh -target='proxmox_virtual_environment_vm.haos[0]'
# PVE_SSH comes from .env (LAN IP or Tailscale name) unless set.
#
# 1. scripts/check-plan.sh: plans and refuses deletes, replaces, storage and
#    disk changes. Stops here if there's nothing to do.
# 2. scripts/pre-apply.sh: only if the plan changes Proxmox guests. Takes a
#    ZFS snapshot of every pool.
# 3. Shows the summary and asks before applying exactly that plan.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
# Load the Bitwarden secrets if this shell hasn't yet.
if [[ -z "${TF_VAR_state_passphrase:-}" || -z "${BW_API_URL:-}" ]]; then
  # shellcheck disable=SC1091
  source "$repo/scripts/load-secrets.sh"
fi
# Preflight: stop early, with the fix, if anything tofu needs is missing.
"$repo/scripts/doctor.sh" --tofu --quiet || exit 1
# PVE_SSH from the environment, else from .env (scripts/setup-bitwarden.sh).
if [[ -z "${PVE_SSH:-}" && -f "$repo/.env" ]]; then
  PVE_SSH=$(sed -n 's/^PVE_SSH="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$repo/.env")
fi
[[ -n "${PVE_SSH:-}" && "$PVE_SSH" != *tail0000* ]] \
  || { echo "Set PVE_SSH (e.g. root@192.168.1.10) or run scripts/setup-bitwarden.sh" >&2; exit 1; }
export PVE_SSH

CHECK_PLAN_CALLER=1 "$repo/scripts/check-plan.sh" "$@"

cd "$repo/tofu"
json=$(tofu show -json safe.tfplan)
changes=$(jq -r '.resource_changes[]?
  | select(.change.actions != ["no-op"] and .change.actions != ["read"])
  | "\(.change.actions | join(",")) \(.address)"' <<<"$json")
imports=$(jq -r '[.resource_changes[]? | select(.change.importing != null)] | length' <<<"$json")
if [[ -z "$changes" && "$imports" == 0 ]]; then
  echo "Nothing to apply."
  rm -f safe.tfplan
  exit 0
fi

if grep -qE ' proxmox_virtual_environment_(vm|container)\.' <<<"$changes"; then
  echo "The plan changes Proxmox guests: taking a ZFS snapshot first."
  "$repo/scripts/pre-apply.sh"
fi

echo
echo "Changes:"
if [[ -n "$changes" ]]; then
  while IFS= read -r l; do echo "  $l"; done <<<"$changes"
fi
((imports > 0)) && echo "  $imports import(s)"
read -r -p "Apply exactly this plan? [y/N] " ok
if [[ "$ok" =~ ^[Yy]$ ]]; then
  # One resource at a time: Bitwarden answers "429 Too Many Requests" when
  # several secrets are created at once. Override with TOFU_APPLY_PARALLELISM.
  if ! tofu apply -parallelism="${TOFU_APPLY_PARALLELISM:-1}" safe.tfplan; then
    rm -f safe.tfplan
    echo >&2
    echo "The apply stopped partway. What was created is saved in the state," >&2
    echo "so running scripts/apply.sh again picks up where it left off." >&2
    exit 1
  fi
  rm -f safe.tfplan
  ids="$repo/ansible/inventory/group_vars/all/bitwarden_ids.yml"
  if [[ -f "$ids" ]]; then
    echo "Ansible's secret IDs are in ansible/inventory/group_vars/all/bitwarden_ids.yml."
  else
    echo "WARNING: tofu didn't write ansible/inventory/group_vars/all/bitwarden_ids.yml." >&2
    echo "         Playbooks that read Bitwarden secrets will fail until it exists." >&2
  fi
else
  echo "Not applied. The checked plan is in tofu/safe.tfplan."
fi
