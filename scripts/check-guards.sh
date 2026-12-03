#!/usr/bin/env bash
# Static checks that run in CI (no Proxmox access needed).
#   1. Every guest resource has prevent_destroy = true.
#   2. No storage resources are defined in tofu.
#   3. Ansible never touches ZFS, disks, partitions or mounts.
#   4. Scripts never change ZFS (no snapshots, destroys, ...).
#   5. No guest storage in tofu or Ansible names a ZFS storage (guest disks
#      and rootfs go on the local drives, e.g. local-lvm).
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

# 4. Scripts must not change ZFS either (project rule: nothing on ZFS
#    changes). Read-only listing is fine; snapshots, destroys and any other
#    change are not.
if grep -nE '\b(zfs|zpool)[[:space:]]+(snapshot|destroy|create|rollback|set|inherit|rename|promote|clone|send|receive|recv|import|export|add|remove|attach|detach|replace|scrub|trim|upgrade|offline|online|clear|labelclear)\b' scripts/*.sh \
     | grep -vE '^[^:]+:[0-9]+:\s*#'; then
  echo "BLOCKED: scripts must not change ZFS pools or datasets" >&2
  fail=1
fi

# 5. Guest storage never names a ZFS storage.
zfs_store=$( { grep -nEi '(datastore_id|default)[[:space:]]*=[[:space:]]*"[^"]*zfs' tofu/*.tf 2>/dev/null || true
  grep -rnEi --include='*.yml' '^[[:space:]]*[a-z_]*(storage|datastore)[a-z_]*:[[:space:]]*["'"'"']?[^#]*zfs' ansible 2>/dev/null || true; } )
if [[ -n "$zfs_store" ]]; then
  echo "BLOCKED: guest storage must be on the local drives, not ZFS:" >&2
  while IFS= read -r l; do echo "  - $l" >&2; done <<<"$zfs_store"
  fail=1
fi

if (( fail )); then exit 1; fi
echo "Guard checks passed."
