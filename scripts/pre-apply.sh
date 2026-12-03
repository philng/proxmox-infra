#!/usr/bin/env bash
# Safety net to run right before any `tofu apply` that changes real guests.
#
#   scripts/pre-apply.sh     # PVE_SSH from .env unless set
#
# 1. Checks that every guest on the node has a vzdump/PBS backup newer than
#    MAX_BACKUP_AGE_HOURS (default 48). Stops here if any guest has none.
# 2. Takes a recursive snapshot of every ZFS pool, named
#    <pool>@pre-tofu-<timestamp>. Snapshots are read-only and only add data;
#    nothing existing is changed. Roll back or remove them by hand (see
#    docs/SAFETY.md).
#
# Set SKIP_SNAPSHOT=1 to only run the backup check.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
# PVE_SSH from the environment, else from .env (scripts/setup-bitwarden.sh).
if [[ -z "${PVE_SSH:-}" && -f "$repo/.env" ]]; then
  PVE_SSH=$(sed -n 's/^PVE_SSH="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$repo/.env")
fi
[[ -n "${PVE_SSH:-}" && "$PVE_SSH" != *tail0000* ]] \
  || { echo "Set PVE_SSH (e.g. root@192.168.1.10) or run scripts/setup-bitwarden.sh" >&2; exit 1; }
export PVE_SSH

max_age_h=${MAX_BACKUP_AGE_HOURS:-48}
command -v jq >/dev/null || { echo "jq is required" >&2; exit 2; }

remote() { ssh -o BatchMode=yes "$PVE_SSH" "$@"; }

node=${PVE_NODE:-$(remote hostname)}
echo "Node: $node"

# --- 1. Backups ------------------------------------------------------------
guests=$( { remote pvesh get "/nodes/$node/qemu" --output-format json
            remote pvesh get "/nodes/$node/lxc"  --output-format json; } \
          | jq -rs 'add | .[] | "\(.vmid) \(.name // "-")"' | sort -n)

storages=$(remote pvesh get "/nodes/$node/storage" --content backup --output-format json \
           | jq -r '.[] | select(.active == 1 or .active == null) | .storage')
if [[ -z "$storages" ]]; then
  echo "BLOCKED: no storage on $node holds backups. Set up vzdump or PBS first." >&2
  exit 1
fi

backups=$(for s in $storages; do
            remote pvesh get "/nodes/$node/storage/$s/content" --content backup --output-format json
          done | jq -s 'add // [] | group_by(.vmid) | map({key: (.[0].vmid|tostring), value: (map(.ctime)|max)}) | from_entries')

now=$(date +%s)
fail=0
while read -r vmid name; do
  [[ -n "$vmid" ]] || continue
  newest=$(jq -r --arg id "$vmid" '.[$id] // 0' <<<"$backups")
  age_h=$(( (now - newest) / 3600 ))
  if (( newest == 0 )); then
    echo "  MISSING  $vmid $name: no backup found" >&2; fail=1
  elif (( age_h > max_age_h )); then
    echo "  STALE    $vmid $name: newest backup is ${age_h}h old (limit ${max_age_h}h)" >&2; fail=1
  else
    echo "  OK       $vmid $name: backup ${age_h}h old"
  fi
done <<<"$guests"

if (( fail )); then
  echo "BLOCKED: back up the guests above before applying." >&2
  exit 1
fi

# --- 2. Snapshots ----------------------------------------------------------
if [[ "${SKIP_SNAPSHOT:-0}" == 1 ]]; then
  echo "Skipping snapshots (SKIP_SNAPSHOT=1)."
  exit 0
fi

snap="pre-tofu-$(date +%Y%m%d-%H%M%S)"
# shellcheck disable=SC2016  # expanded on the node, not here
remote 'set -e; for p in $(zpool list -H -o name); do zfs snapshot -r "$p@'"$snap"'"; echo "  snapshot $p@'"$snap"'"; done'
echo "Safety net ready. Snapshot name: $snap"
echo "Now run scripts/check-plan.sh and apply only the plan it approves."
