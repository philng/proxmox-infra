#!/usr/bin/env bash
# Adopt existing Proxmox guests into OpenTofu state in one go.
#
#   source scripts/load-secrets.sh
#   scripts/adopt-guests.sh adguard fileserver           # names as in Proxmox
#   scripts/adopt-guests.sh files=fileserver-01          # tofu name=Proxmox name
#   scripts/adopt-guests.sh adguard=101                  # tofu name=VMID
#
# What it does (it never changes anything on the node):
#   1. Looks up each guest's VMID and type (LXC or VM) through the Proxmox API,
#      using the token stored in Bitwarden (proxmox/api-token).
#   2. Writes tofu/imports.tf with one import block per guest that isn't in
#      state yet.
#   3. For guests with no resource in the code yet, runs
#      `tofu plan -generate-config-out` and patches every generated resource:
#        - the lifecycle guards from tofu/guests.tf.example
#        - the operating_system.template_file_id placeholder (LXCs)
#      The result is appended to tofu/guests.tf.
#   4. Runs scripts/check-plan.sh targeted at those guests only. It refuses
#      anything but a clean import.
#   5. Asks before applying. Applying an import plan only writes local state.
#      Afterwards tofu/imports.tf is deleted.
#
# If the plan isn't clean (for example the generated config has an attribute
# that differs from the live guest), fix tofu/guests.tf and run the same
# command again. Generation is skipped for guests that already have code.
#
# Works with the read-only (PVEAuditor) token.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck disable=SC1091 # scripts/lib/ask.sh
. "$repo/scripts/lib/ask.sh"
tofu_dir="$repo/tofu"
placeholder="local:vztmpl/imported-placeholder.tar.zst"
# Container attributes tofu ignores besides the storage ones, because the
# provider imports them differently from how it generates them:
#   cpu[0].units, initialization[0].entrypoint: generated as 0 / "", which it
#     then rejects, so they're left out of the code
#   timeout_*: provider-side settings that import as null but default to a
#     number, which would show as an update; they never touch Proxmox
ct_ignore="cpu[0].units,initialization[0].entrypoint,timeout_clone,timeout_create,timeout_delete,timeout_start,timeout_update"

die() { echo "ERROR: $*" >&2; exit 1; }

(($#)) || die "usage: $0 <guest>[=<proxmox name>] ...   e.g. $0 adguard fileserver"
for cmd in tofu jq curl bws-kit; do
  command -v "$cmd" >/dev/null || die "$cmd is required"
done
# Load the Bitwarden secrets if this shell hasn't yet.
if [[ -z "${TF_VAR_state_passphrase:-}" || -z "${BW_API_URL:-}" ]]; then
  # shellcheck disable=SC1091
  source "$repo/scripts/load-secrets.sh"
fi
# Preflight: stop early, with the fix, if anything tofu needs is missing.
"$repo/scripts/doctor.sh" --tofu --quiet || exit 1
: "${PROXMOX_VE_ENDPOINT:?set PROXMOX_VE_ENDPOINT in .env}"

# --- 1. Look up the guests -------------------------------------------------
token=$(bws-kit get proxmox/api-token -p proxmox-infra 2>/dev/null || true)
[[ -n "$token" ]] || die "secret proxmox/api-token not found in Bitwarden"

curl_opts=(-fsS -H "Authorization: PVEAPIToken=$token")
[[ "${PROXMOX_VE_INSECURE:-false}" == true ]] && curl_opts+=(-k)
guests_json=$(curl "${curl_opts[@]}" \
  "${PROXMOX_VE_ENDPOINT%/}/api2/json/cluster/resources?type=vm" | jq '.data')
unset token
if [[ "$(jq length <<<"$guests_json")" == 0 ]]; then
  die "the API token can't see any guests. It's privilege-separated, so the user
  tofu@pve needs the role as well as the token. Fix it with:
    scripts/token-role.sh readonly"
fi

cd "$tofu_dir"
"$repo/scripts/tofu-init.sh"
state=$(tofu state list 2>/dev/null || true)

imports=()  # "address|node/vmid"
targets=()
to_generate=0
for arg in "$@"; do
  tf_name=${arg%%=*}
  pve_name=${arg#*=}
  [[ "$tf_name" =~ ^[a-z][a-z0-9_-]*$ ]] || die "bad tofu name: $tf_name"

  # Match by Proxmox name, or by VMID (e.g. adguard=101).
  match=$(jq -c --arg n "$pve_name" '[.[] | select(.name == $n or (.vmid | tostring) == $n)]' <<<"$guests_json")
  case $(jq length <<<"$match") in
    0) die "no guest named '$pve_name' on Proxmox. The token can see: $(jq -r '[.[] | "\(.vmid) \(.name)"] | join(", ")' <<<"$guests_json")" ;;
    1) ;;
    *) die "more than one guest is named '$pve_name'. Use a unique name." ;;
  esac
  node=$(jq -r '.[0].node' <<<"$match")
  vmid=$(jq -r '.[0].vmid' <<<"$match")
  case $(jq -r '.[0].type' <<<"$match") in
    lxc) type=proxmox_virtual_environment_container ;;
    qemu) type=proxmox_virtual_environment_vm ;;
    *) die "$pve_name is neither an LXC nor a VM" ;;
  esac
  addr="$type.$tf_name"

  if grep -qxF "$addr" <<<"$state"; then
    echo "  skip     $addr (already in state)"
    continue
  fi
  echo "  import   $addr  <-  $node/$vmid ($pve_name)"
  imports+=("$addr|$node/$vmid")
  targets+=("-target=$addr")
  grep -qE "^resource \"$type\" \"$tf_name\"" ./*.tf || to_generate=1
done

if ((${#imports[@]} == 0)); then
  echo "Nothing to import."
  rm -f imports.tf
  exit 0
fi

# --- 2. Import blocks ------------------------------------------------------
{
  echo "# Written by scripts/adopt-guests.sh. Deleted again after the import."
  for i in "${imports[@]}"; do
    printf '\nimport {\n  to = %s\n  id = "%s"\n}\n' "${i%%|*}" "${i#*|}"
  done
} >imports.tf

# --- 3. Generate and guard the resource code -------------------------------
if ((to_generate)); then
  gen=generated.tf.tmp
  rm -f "$gen"
  echo "Generating resource code..."
  tofu plan -input=false -generate-config-out="$gen" >/dev/null \
    || { [[ -s "$gen" ]] || die "tofu plan failed before generating code (output above)"; }
  [[ -s "$gen" ]] || die "tofu generated no code"

  # The provider writes two unset values that its own validation then
  # rejects: entrypoint = "" and cpu units = 0. Drop them; the lifecycle
  # block below ignores both, so the live values stay and the plan is clean.
  awk -v ph="$placeholder" -v extra="$ct_ignore" '
    /^[ \t]+entrypoint[ \t]*=[ \t]*""[ \t]*$/ { next }
    /^[ \t]+units[ \t]*=[ \t]*0[ \t]*$/ { next }
    /^resource "proxmox_virtual_environment_(container|vm)"/ {
      res = $2; gsub(/"/, "", res); in_os = 0; has_tpl = 0
    }
    res ~ /container/ && /^  operating_system {/ { in_os = 1; has_tpl = 0 }
    in_os && /^    template_file_id/ {
      print "    template_file_id = \"" ph "\" # placeholder, see guests.tf.example"
      has_tpl = 1; next
    }
    in_os && /^  }/ {
      if (!has_tpl) print "    template_file_id = \"" ph "\" # placeholder, see guests.tf.example"
      in_os = 0
    }
    res != "" && /^}/ {
      print ""
      print "  lifecycle {"
      print "    prevent_destroy = true"
      print "    ignore_changes = ["
      if (res ~ /container/) {
        print "      disk,               # root filesystem volume"
        print "      mount_point,        # extra volumes and bind mounts of ZFS datasets"
        print "      device_passthrough, # /dev/net/tun for Tailscale, added by Ansible"
        print "      operating_system,   # template_file_id is a placeholder"
        n = split(extra, xs, ",")
        for (i = 1; i <= n; i++) print "      " xs[i] ","
      } else {
        print "      disk,"
        print "      efi_disk,"
        print "      tpm_state,"
      }
      print "    ]"
      print "  }"
      res = ""
    }
    { print }
  ' "$gen" >"$gen.guarded"
  # Keep the generated code but drop its generic header.
  grep -v '^# Please review these resources' "$gen.guarded" >>guests.tf
  rm -f "$gen" "$gen.guarded"
  tofu fmt guests.tf >/dev/null
  "$repo/scripts/check-guards.sh"
  echo "Added guarded resources to tofu/guests.tf. Review it before you commit."
fi

# Code generated by an earlier run (before the clean-up above existed) may
# still hold the values the provider rejects; drop those few known ones.
if [[ -f guests.tf ]] && grep -qE '^[[:space:]]+(entrypoint[[:space:]]*=[[:space:]]*""|units[[:space:]]*=[[:space:]]*0)[[:space:]]*$' guests.tf; then
  grep -vE '^[[:space:]]+(entrypoint[[:space:]]*=[[:space:]]*""|units[[:space:]]*=[[:space:]]*0)[[:space:]]*$' guests.tf >guests.tf.tmp
  mv guests.tf.tmp guests.tf
  tofu fmt guests.tf >/dev/null
  echo "Removed values the provider rejects (entrypoint = \"\", units = 0) from tofu/guests.tf."
fi
# ...and give containers from an earlier run the same ignore_changes entries
# that freshly generated code gets (adds only the missing ones).
if [[ -f guests.tf ]]; then
  awk -v extra="$ct_ignore" '
    /^resource "proxmox_virtual_environment_container"/ { ct = 1; delete seen }
    /^resource / && !/proxmox_virtual_environment_container/ { ct = 0 }
    ct && /^    ignore_changes = \[/ { in_ic = 1 }
    in_ic && /^      [^ ]/ { e = $1; sub(/,$/, "", e); seen[e] = 1 }
    in_ic && /^    \]/ {
      n = split(extra, xs, ",")
      for (i = 1; i <= n; i++) if (!(xs[i] in seen)) { print "      " xs[i] ","; added++ }
      in_ic = 0
    }
    { print }
    END { if (added) print added > "/dev/stderr" }
  ' guests.tf >guests.tf.tmp 2>guests.tf.added
  mv guests.tf.tmp guests.tf
  if [[ -s guests.tf.added ]]; then
    tofu fmt guests.tf >/dev/null
    echo "Added $(cat guests.tf.added) missing ignore_changes entr(y/ies) to tofu/guests.tf (provider quirks, see ct_ignore in this script)."
  fi
  rm -f guests.tf.added
fi

# --- 4. Guarded plan -------------------------------------------------------
CHECK_PLAN_CALLER=1 "$repo/scripts/check-plan.sh" "${targets[@]}"

json=$(tofu show -json safe.tfplan)
unexpected=$(jq -r '.resource_changes[]?
  | select(.change.actions != ["no-op"] and .change.actions != ["read"])
  | "\(.address) (\(.change.actions | join(",")))"' <<<"$json")
if [[ -n "$unexpected" ]]; then
  echo "BLOCKED: the plan does more than import. Make guests.tf match the live guests:" >&2
  while IFS= read -r l; do echo "  - $l" >&2; done <<<"$unexpected"
  # Every attribute that would change, as live -> code.
  echo "What would change (live value -> value in guests.tf):" >&2
  jq -r '.resource_changes[]?
    | select(.change.actions != ["no-op"] and .change.actions != ["read"])
    | .address as $a | .change as $c
    | ([$c.before, $c.after] | map((. // {}) | [paths(type != "object" and type != "array")]) | add | unique)[]
    | . as $p
    | (try ($c.before | getpath($p)) catch null) as $b
    | (try ($c.after | getpath($p)) catch null) as $f
    | (try ($c.after_unknown | getpath($p)) catch false) as $u
    | select($b != $f or $u == true)
    | "  \($a | sub("proxmox_virtual_environment_container."; "")): \($p | map(tostring) | join(".")) = \($b | tojson) -> \(if $u == true then "(known after apply)" else ($f | tojson) end)"' <<<"$json" >&2
  echo "Paste these lines if you need help; nothing was applied." >&2
  rm -f safe.tfplan
  exit 1
fi

# --- 5. Apply (state only) -------------------------------------------------
if ask_yn "Plan is import-only. Record ${#imports[@]} guest(s) in state now?" N; then
  tofu apply safe.tfplan
  rm -f imports.tf safe.tfplan
  echo "Done. Commit tofu/guests.tf (imports.tf was removed)."
else
  echo "Not applied. To apply later: cd tofu && tofu apply safe.tfplan && rm imports.tf"
fi
