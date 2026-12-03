#!/usr/bin/env bash
# Switch the tofu API token between read-only and the narrow TofuGuests role.
#
#   PVE_SSH=root@pve scripts/token-role.sh guests     # let tofu manage guests
#   PVE_SSH=root@pve scripts/token-role.sh readonly   # back to PVEAuditor
#   PVE_SSH=root@pve scripts/token-role.sh status     # show the current role
#
# Runs pveum on the node over SSH. Safe to re-run. The token value doesn't
# change, so nothing in Bitwarden needs updating. TofuGuests has no storage
# admin, node settings or permission rights (docs/SAFETY.md#api-token).
set -euo pipefail

mode=${1:-}
case $mode in
  guests | readonly | status) ;;
  *) echo "usage: $0 guests|readonly|status" >&2; exit 2 ;;
esac
pve_ssh=${PVE_SSH:-root@pve}
token='tofu@pve!automation'

# Keep this list in step with docs/SAFETY.md.
privs="VM.Allocate VM.Audit VM.Clone VM.Config.CDROM VM.Config.CPU \
VM.Config.Cloudinit VM.Config.Disk VM.Config.HWType VM.Config.Memory \
VM.Config.Network VM.Config.Options VM.Migrate VM.PowerMgmt \
Datastore.AllocateSpace Datastore.Audit SDN.Use Sys.Audit"

ssh -o BatchMode=yes "$pve_ssh" MODE="$mode" TOKEN="'$token'" PRIVS="'$privs'" bash -s <<'REMOTE'
set -euo pipefail
roles() {
  pveum acl list --output-format json \
    | python3 -c 'import json,os,sys; print(" ".join(sorted(a["roleid"] for a in json.load(sys.stdin) if a.get("ugid")==os.environ["TOKEN"] and a.get("path")=="/")))'
}
pveum user token list tofu@pve --output-format json | grep -q '"tokenid":"automation"' \
  || { echo "Token $TOKEN not found. Run scripts/setup-bitwarden.sh with PVE_SSH first." >&2; exit 1; }

case $MODE in
  status) ;;
  guests)
    if pveum role list --output-format json | grep -q '"roleid":"TofuGuests"'; then
      pveum role modify TofuGuests -privs "$PRIVS"
    else
      pveum role add TofuGuests -privs "$PRIVS"
    fi
    pveum acl modify / --tokens "$TOKEN" --roles TofuGuests
    pveum acl delete / --tokens "$TOKEN" --roles PVEAuditor 2>/dev/null || true
    ;;
  readonly)
    pveum acl modify / --tokens "$TOKEN" --roles PVEAuditor
    pveum acl delete / --tokens "$TOKEN" --roles TofuGuests 2>/dev/null || true
    ;;
esac
echo "$TOKEN on /: $(roles)"
REMOTE
