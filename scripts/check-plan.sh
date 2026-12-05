#!/usr/bin/env bash
# shellcheck disable=SC2016  # single-quoted strings below are jq filters
# Make a plan and refuse it if it could harm existing guests or storage.
#
# Usage:  scripts/check-plan.sh [extra tofu plan args]
# On success it leaves tofu/safe.tfplan. Apply exactly that plan:
#   cd tofu && tofu apply safe.tfplan
#
# Fails if the plan:
#   - deletes or replaces anything (except rotating generated passwords/keys)
#   - touches any storage resource (storage is never managed here)
#   - changes the disks, EFI/TPM disks or mount points of an existing guest
#   - puts a new or changed guest's disks on a ZFS storage (local drives only)
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$here/.."
# Load the Bitwarden secrets if this shell hasn't yet.
if [[ -z "${TF_VAR_state_passphrase:-}" || -z "${BW_API_URL:-}" ]]; then
  # shellcheck disable=SC1091
  source "$repo/scripts/load-secrets.sh"
fi
# Settings in .env (e.g. TF_VAR_haos_enabled) win over this shell's older exports.
if [[ -f "$repo/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$repo/.env"
  set +a
fi
cd "$here/../tofu"
command -v jq >/dev/null || { echo "jq is required" >&2; exit 2; }

"$here/tofu-init.sh"

plan=safe.tfplan
rm -f "$plan"
tofu plan -input=false -out="$plan" "$@"
json=$(tofu show -json "$plan")

fail=0
report() { # $1 = heading, $2 = jq filter producing lines
  local out
  out=$(jq -r "$2" <<<"$json")
  if [[ -n "$out" ]]; then
    echo "BLOCKED: $1" >&2
    while IFS= read -r l; do echo "  - $l" >&2; done <<<"$out"
    fail=1
  fi
}

# Generated values (passwords, SSH keys, the local IDs file, the tailnet auth
# key once it expires) are replaced on purpose when you rotate credentials. They live only in state and Bitwarden.
# A generated password or key may also just go away (e.g. a guest dropped from
# guest_credentials); deleting the Bitwarden secret that holds it is still blocked,
# except the Samba password of a user you moved to samba_users_absent
# (host_vars/fileserver/samba.yml), which is removed on purpose.
report "plan deletes or replaces resources" '
  (.planned_values.outputs.samba_users_retired.value // []) as $retired
  | .resource_changes[]? | select(.change.actions | index("delete"))
  | select((.type | test("^(random_password|tls_private_key|tailscale_tailnet_key)$")) | not)
  | select(((.address | test("^bitwarden-secrets_secret\\.samba_password\\[")) and (.change.actions == ["delete"])
           and ((.index // "") as $i | $retired | index($i))) | not)
  | select(((.type == "local_file") and (.change.actions | index("create"))) | not)
  | "\(.address) (\(.change.actions | join(" -> ")))"'

report "plan touches storage resources (storage is managed by hand)" '
  .resource_changes[]?
  | select(.type | test("storage|zfs|disk"; "i"))
  | select(.change.actions != ["no-op"] and .change.actions != ["read"])
  | "\(.address) (\(.change.actions | join(",")))"'

report "plan changes disks or mount points of an existing guest" '
  .resource_changes[]?
  | select(.type == "proxmox_virtual_environment_vm" or .type == "proxmox_virtual_environment_container")
  | select(.change.actions | index("update"))
  | . as $r
  | ["disk", "efi_disk", "tpm_state", "mount_point"][]
  # after_unknown holds an empty skeleton ([{}], [{"speed":[]}]) for nested
  # blocks even when nothing is unknown; only a real `true` leaf counts.
  | select(($r.change.before[.] // null) != ($r.change.after[.] // null)
           or ([($r.change.after_unknown[.] // false) | .. | select(. == true)] | length) > 0)
  | "\($r.address): \(.)"'

# Guest disks (new or changed guests) only on the local drives, never on a
# ZFS storage. Asks the node what type each storage is; if it can't tell, it
# refuses.
stores=$(jq -r '.resource_changes[]?
  | select(.type == "proxmox_virtual_environment_vm" or .type == "proxmox_virtual_environment_container")
  | select(.change.actions | (index("create") or index("update")))
  | (.change.after // {})
  | [(.disk // [])[]?.datastore_id, (.efi_disk // [])[]?.datastore_id, (.tpm_state // [])[]?.datastore_id][]
  | select(. != null and . != "")' <<<"$json" | sort -u)
if [[ -n "$stores" ]]; then
  pve_token=$(bws secret list --output json 2>/dev/null \
    | jq -r '[.[] | select(.key == "proxmox/api-token")][0].value // empty')
  curl_k=()
  [[ "${PROXMOX_VE_INSECURE:-false}" == true ]] && curl_k=(-k)
  while IFS= read -r st; do
    st_type=""
    if [[ -n "$pve_token" && -n "${PROXMOX_VE_ENDPOINT:-}" ]]; then
      st_type=$(curl -fsS --connect-timeout 5 ${curl_k[@]+"${curl_k[@]}"} \
        -H "Authorization: PVEAPIToken=$pve_token" \
        "${PROXMOX_VE_ENDPOINT%/}/api2/json/nodes/${TF_VAR_node_name:-pve}/storage/$st/status" 2>/dev/null \
        | jq -r '.data.type // empty' 2>/dev/null || true)
    fi
    if [[ -z "$st_type" ]]; then
      echo "BLOCKED: couldn't ask the node what kind of storage \"$st\" is, so guest disks can't go there" >&2
      fail=1
    elif [[ "$st_type" == zfs* || "$st" =~ [Zz][Ff][Ss] ]]; then
      echo "BLOCKED: a guest disk would go on \"$st\" ($st_type). Guest disks stay off ZFS; use local-lvm." >&2
      fail=1
    else
      echo "Guest disks go on $st ($st_type), not ZFS."
    fi
  done <<<"$stores"
  unset pve_token
fi

if (( fail )); then
  rm -f "$plan"
  echo "Plan refused. Nothing was applied." >&2
  exit 1
fi

retired=$(jq -r '[.resource_changes[]? | select(.change.actions == ["delete"])
  | select(.address | test("^bitwarden-secrets_secret\\.samba_password\\[")) | .index] | join(", ")' <<<"$json")
[[ -z "$retired" ]] || echo "Removes the Bitwarden Samba password of retired user(s): $retired (samba_users_absent)."

echo "Plan passed the safety checks."
# adopt-guests.sh and apply.sh check further and ask before applying.
[[ -n "${CHECK_PLAN_CALLER:-}" ]] || echo "Apply exactly this plan with: cd tofu && tofu apply $plan"
