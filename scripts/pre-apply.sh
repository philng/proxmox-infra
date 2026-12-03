#!/usr/bin/env bash
# Safety net to run right before any `tofu apply` that changes real guests.
#
#   scripts/pre-apply.sh     # PVE_SSH from .env unless set
#
# Takes a recursive snapshot of every ZFS pool, named
# <pool>@pre-tofu-<timestamp>. Snapshots are read-only and only add data;
# nothing existing is changed. Roll back or remove them by hand (see
# docs/SAFETY.md). A snapshot lives on the same pools, so it is not a backup.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
# PVE_SSH from the environment, else from .env (scripts/setup-bitwarden.sh).
if [[ -z "${PVE_SSH:-}" && -f "$repo/.env" ]]; then
  PVE_SSH=$(sed -n 's/^PVE_SSH="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$repo/.env")
fi
[[ -n "${PVE_SSH:-}" && "$PVE_SSH" != *tail0000* ]] \
  || { echo "Set PVE_SSH (e.g. root@192.168.1.10) or run scripts/setup-bitwarden.sh" >&2; exit 1; }
export PVE_SSH

remote() { ssh -o BatchMode=yes "$PVE_SSH" "$@"; }

node=${PVE_NODE:-$(remote hostname)}
echo "Node: $node"

snap="pre-tofu-$(date +%Y%m%d-%H%M%S)"
# shellcheck disable=SC2016  # expanded on the node, not here
remote 'set -e; for p in $(zpool list -H -o name); do zfs snapshot -r "$p@'"$snap"'"; echo "  snapshot $p@'"$snap"'"; done'
echo "Snapshot taken: $snap"
