#!/usr/bin/env bash
# Static checks that run in CI (no Proxmox access needed).
#   1. Every guest resource has prevent_destroy = true.
#   2. No storage resources are defined in tofu.
#   3. Ansible never touches ZFS, disks, partitions or mounts.
#   4. Scripts never change ZFS (no snapshots, destroys, ...).
#   5. No guest storage in tofu or Ansible names a ZFS storage (guest disks
#      and rootfs go on the local drives, e.g. local-lvm).
#   6. Nothing home-specific in git: no MACs, LAN or Tailscale addresses, or
#      tailnet names (they go in home.yml, .env or Bitwarden). Examples use
#      documentation addresses (192.0.2.x) and BC:24:11:00:00:xx.
#   7. Every guest carries the Proxmox tag "tofu" and takes its VLAN tag from
#      guest_vlans (lan.yml), so unifi-infra knows to leave it alone
#      (docs/NETWORK.md#shared-with-unifi-infra).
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

# 6. Home-specific details stay out of git (written as if it were public).
#    The app configs pulled from the guests (ansible/files/apps) still carry
#    LAN addresses: they need templating first, so they're skipped for now.
home_re='([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}|\b(192\.168|10)\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\b|\b100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]{1,3}\.[0-9]{1,3}\b|\btail[0-9a-z]+\.ts\.net'
leaks=$(git ls-files -z 2>/dev/null | grep -zv -e '^ansible/files/apps/' -e '^scripts/check-guards.sh$' \
  | xargs -0 grep -nIE "$home_re" 2>/dev/null \
  | grep -vE 'BC:24:11:00:00:[0-9A-F]{2}|tail(0000|1234)\.ts\.net' || true)
if [[ -n "$leaks" ]]; then
  echo "BLOCKED: home-specific details in git (put them in home.yml, .env or Bitwarden):" >&2
  while IFS= read -r l; do echo "  - ${l:0:160}" >&2; done <<<"$leaks"
  fail=1
fi

# 7. Guests are marked as this repo's ("tofu" tag) and their VLAN tag comes
#    only from guest_vlans, never a literal (docs/NETWORK.md#shared-with-unifi-infra).
for f in tofu/*.tf; do
  [[ -e "$f" ]] || continue
  unmarked=$(awk '
    /^resource "proxmox_virtual_environment_(vm|container)"/ {
      if (name != "" && !marked) print name
      name = $2 "." $3; gsub(/"/, "", name); marked = 0; next
    }
    /^resource / { if (name != "" && !marked) print name; name = ""; next }
    /^[[:space:]]*tags[[:space:]]*=[[:space:]]*\[[^]]*"tofu"/ { marked = 1 }
    END { if (name != "" && !marked) print name }
  ' "$f")
  if [[ -n "$unmarked" ]]; then
    echo "BLOCKED: guest without tags = [\"tofu\", ...] in $f (unifi-infra would retag it):" >&2
    while IFS= read -r l; do echo "  - $l" >&2; done <<<"$unmarked"
    fail=1
  fi
done
literal_vlan=$(grep -nE '^[[:space:]]*vlan_id[[:space:]]*=' tofu/*.tf 2>/dev/null \
  | grep -vE 'vlan_id[[:space:]]*=[[:space:]]*lookup\(local\.guest_vlans,' || true)
if [[ -n "$literal_vlan" ]]; then
  echo "BLOCKED: a guest's VLAN tag must be lookup(local.guest_vlans, ...) (set it in lan.yml):" >&2
  while IFS= read -r l; do echo "  - $l" >&2; done <<<"$literal_vlan"
  fail=1
fi

if (( fail )); then exit 1; fi
echo "Guard checks passed."
