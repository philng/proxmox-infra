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
# 2. Shows the summary (and, for guests, each setting that changes) and asks.
# 3. On yes: scripts/pre-apply.sh, only if the plan changes Proxmox guests
#    (a ZFS snapshot of every pool), then applies exactly that plan.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
# Load the Bitwarden secrets if this shell hasn't yet.
if [[ -z "${TF_VAR_state_passphrase:-}" || -z "${BW_API_URL:-}" ]]; then
  # shellcheck disable=SC1091
  source "$repo/scripts/load-secrets.sh"
fi
# Settings in .env (TF_VAR_haos_enabled and the like) win over whatever this
# shell exported earlier, so a change made with scripts/env-set.sh or
# setup-bitwarden.sh counts without opening a new terminal.
if [[ -f "$repo/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$repo/.env"
  set +a
fi
# Say which VMs are off, since an off VM is simply left out of the plan.
for vm in haos:"Home Assistant OS" fedora:Fedora; do
  var="TF_VAR_${vm%%:*}_enabled"
  if [[ "${!var:-false}" != true ]]; then
    echo "The ${vm#*:} VM is off ($var isn't true). To create it: scripts/env-set.sh $var true"
  fi
done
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

echo
echo "Changes:"
if [[ -n "$changes" ]]; then
  while IFS= read -r l; do echo "  $l"; done <<<"$changes"
fi
((imports > 0)) && echo "  $imports import(s)"

# For guests, say exactly which settings change (live value -> new value),
# so a surprise is visible before anything happens.
guest_diff=$(jq -r '.resource_changes[]?
  | select(.type | test("^proxmox_virtual_environment_(vm|container)$"))
  | select(.change.actions | index("update"))
  | . as $r
  | (($r.change.before // {}) | keys) + (($r.change.after // {}) | keys)
    + (($r.change.after_unknown // {}) | keys) | unique[]
  | select(($r.change.before[.] // null) != ($r.change.after[.] // null)
           or (($r.change.after_unknown // {})[.] // false) != false)
  | "  \($r.address).\(.): \($r.change.before[.] // null | tojson | .[0:200]) -> \(
      if (($r.change.after_unknown // {})[.] // false) != false then "(known after apply)"
      else ($r.change.after[.] // null | tojson | .[0:200]) end)"' <<<"$json")
if [[ -n "$guest_diff" ]]; then
  echo
  echo "Guest settings that change (live -> new):"
  echo "$guest_diff"
fi

# Guest changes that reach Proxmox. Filling in vm_id in state (null -> the
# guest's own ID, e.g. after an import) is bookkeeping only: no snapshot.
guests_change=$(jq -r '[.resource_changes[]?
  | select(.type | test("^proxmox_virtual_environment_(vm|container)$"))
  | select(.change.actions != ["no-op"] and .change.actions != ["read"])
  | select(
      (.change.actions == ["update"])
      and ([ (.change.before // {}) as $b | (.change.after // {}) as $a
             | (($b | keys) + ($a | keys)) | unique[] | select($b[.] != $a[.]) ] == ["vm_id"])
      and (.change.before.vm_id == null)
      and ((.change.after.vm_id | tostring) == (.change.before.id // ""))
      | not)
  ] | length' <<<"$json")
echo
((guests_change)) && echo "Answering y first takes a ZFS snapshot of every pool (a rollback point), then applies."
read -r -p "Apply exactly this plan? [y/N] " ok
if [[ "$ok" =~ ^[Yy]$ ]]; then
  if ((guests_change)); then
    echo "Taking a ZFS snapshot before changing guests."
    "$repo/scripts/pre-apply.sh"
  fi
  approved="$changes"
  log=$(mktemp)
  trap 'rm -f "$log"' EXIT
  # One resource at a time (TOFU_APPLY_PARALLELISM to change), and when
  # Bitwarden still answers "429 Too Many Requests", wait, plan again and
  # apply what's left. Tofu saves what it created, so a retry only does the
  # rest. A retry never applies anything you didn't approve above.
  attempt=1
  max_attempts=5
  until tofu apply -parallelism="${TOFU_APPLY_PARALLELISM:-1}" safe.tfplan 2>&1 | tee "$log"; [[ ${PIPESTATUS[0]} -eq 0 ]]; do
    rm -f safe.tfplan
    if ! grep -q "429 Too Many Requests" "$log" || ((attempt >= max_attempts)); then
      echo >&2
      echo "The apply stopped partway. What was created is saved in the state," >&2
      echo "so running scripts/apply.sh again picks up where it left off." >&2
      exit 1
    fi
    wait_s=$((attempt * 15))
    echo
    echo "Bitwarden asked to slow down. Waiting ${wait_s}s, then applying what's left (try $((attempt + 1)) of $max_attempts)."
    sleep "$wait_s"
    CHECK_PLAN_CALLER=1 "$repo/scripts/check-plan.sh" "$@"
    left=$(tofu show -json safe.tfplan | jq -r '.resource_changes[]?
      | select(.change.actions != ["no-op"] and .change.actions != ["read"])
      | "\(.change.actions | join(",")) \(.address)"')
    if [[ -z "$left" ]]; then
      rm -f safe.tfplan
      break
    fi
    extra=$(grep -vxF -f <(printf '%s\n' "$approved") <<<"$left" || true)
    if [[ -n "$extra" ]]; then
      rm -f safe.tfplan
      echo "The new plan has changes you didn't approve, so it wasn't applied:" >&2
      while IFS= read -r l; do echo "  $l" >&2; done <<<"$extra"
      echo "Run scripts/apply.sh again to review them." >&2
      exit 1
    fi
    attempt=$((attempt + 1))
  done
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
