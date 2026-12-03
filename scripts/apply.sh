#!/usr/bin/env bash
# The whole safe-apply routine in one command:
#
#   source scripts/load-secrets.sh
#   PVE_SSH=root@pve scripts/apply.sh            # extra args go to tofu plan
#   PVE_SSH=root@pve scripts/apply.sh -target=proxmox_virtual_environment_vm.haos
#
# 1. scripts/check-plan.sh: plans and refuses deletes, replaces, storage and
#    disk changes. Stops here if there's nothing to do.
# 2. scripts/pre-apply.sh: only if the plan changes Proxmox guests. Every
#    guest needs a backup newer than 48h; then a ZFS snapshot of every pool.
# 3. Shows the summary and asks before applying exactly that plan.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
: "${TF_VAR_state_passphrase:?run: source scripts/load-secrets.sh}"
export PVE_SSH=${PVE_SSH:-root@pve}

"$repo/scripts/check-plan.sh" "$@"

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
  echo "The plan changes Proxmox guests: checking backups and taking a snapshot."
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
  tofu apply safe.tfplan
  rm -f safe.tfplan
else
  echo "Not applied. The checked plan is in tofu/safe.tfplan."
fi
