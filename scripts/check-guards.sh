#!/usr/bin/env bash
# Static checks that run in CI (no Proxmox access needed).
#   1. Every guest resource has prevent_destroy = true.
#   2. No storage resources are defined in tofu.
#   3. Ansible never touches ZFS, disks, partitions or mounts.
#   4. No guest storage in tofu or Ansible names a ZFS storage (guest disks
#      and rootfs go on the local drives, e.g. local-lvm).
#   5. No script writes to ZFS (zfs/zpool create, destroy, snapshot, rollback,
#      set, ...): nothing on ZFS changes, not even a snapshot.
set -euo pipefail
cd "$(dirname "$0")/.."

fail=0

# 1. Each vm/container resource block must contain prevent_destroy = true.
for f in tofu/*.tf; do
  [[ -e "$f" ]] || continue
  missing=$(awk '
    /^resource "proxmox_virtual_environment_(vm|container)"/ {
      if (name != "" && !guarded) print name
      name = $2 "." $3; gsub(/"/, "", name); guarded = 0; next
    }
    /^resource / { if (name != "" && !guarded) print name; name = ""; next }
    /prevent_destroy[[:space:]]*=[[:space:]]*true/ { guarded = 1 }
    END { if (name != "" && !guarded) print name }
  ' "$f")
  if [[ -n "$missing" ]]; then
    echo "BLOCKED: guest without prevent_destroy in $f:" >&2
    while IFS= read -r l; do echo "  - $l" >&2; done <<<"$missing"
    fail=1
  fi
done

# 2. No storage resources in tofu.
if grep -nE '^(resource|data)[[:space:]]+"proxmox_virtual_environment_(storage|zfs|disk)' tofu/*.tf 2>/dev/null; then
  echo "BLOCKED: storage is not managed by this repo (see tofu/storage.tf)" >&2
  fail=1
fi

# 3. Ansible must not touch storage.
pattern='(\bzpool\b|\bzfs\b|community\.general\.(zfs|zpool|parted|filesystem|lvg|lvol)|\b(parted|filesystem|lvg|lvol|mount|sgdisk|wipefs|mkfs[.a-z0-9]*|dd)\s*:|/dev/(sd|nvme|disk|zvol))'
if grep -rnEi --include='*.yml' --include='*.yaml' "$pattern" ansible \
     | grep -vE '^[^:]+:[0-9]+:\s*#'; then
  echo "BLOCKED: Ansible must not manage ZFS, disks, partitions or mounts" >&2
  fail=1
fi

# 4. Guest storage never names a ZFS storage.
zfs_store=$( { grep -nEi '(datastore_id|default)[[:space:]]*=[[:space:]]*"[^"]*zfs' tofu/*.tf 2>/dev/null || true
  grep -rnEi --include='*.yml' '^[[:space:]]*[a-z_]*(storage|datastore)[a-z_]*:[[:space:]]*["'"'"']?[^#]*zfs' ansible 2>/dev/null || true; } )
if [[ -n "$zfs_store" ]]; then
  echo "BLOCKED: guest storage must be on the local drives, not ZFS:" >&2
  while IFS= read -r l; do echo "  - $l" >&2; done <<<"$zfs_store"
  fail=1
fi

# 5. Scripts never write to ZFS.
zfs_write=$(grep -nE '\b(zfs|zpool)[[:space:]]+(create|destroy|snapshot|rollback|set|inherit|rename|promote|clone|send|receive|recv|mount|unmount|add|remove|attach|detach|replace|import|export|upgrade|labelclear|split|online|offline|clear|scrub|trim|initialize)\b' scripts/*.sh \
  | grep -vE '^scripts/check-guards\.sh:' | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)
if [[ -n "$zfs_write" ]]; then
  echo "BLOCKED: nothing on ZFS may change (project rule), not even a snapshot:" >&2
  while IFS= read -r l; do echo "  - $l" >&2; done <<<"$zfs_write"
  fail=1
fi

if (( fail )); then exit 1; fi
echo "Guard checks passed."
