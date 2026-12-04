#!/usr/bin/env bash
# Switch the tofu API token between read-only and the narrow TofuGuests role.
#
#   scripts/token-role.sh guests     # let tofu manage guests
#   scripts/token-role.sh readonly   # back to PVEAuditor
#   scripts/token-role.sh status     # show the current role
#
# Runs pveum on the node over SSH (PVE_SSH, from .env unless set). Safe to re-run. The token value doesn't
# change, so nothing in Bitwarden needs updating. TofuGuests has no storage
# admin, node settings or permission rights (docs/SAFETY.md#api-token).
set -euo pipefail

mode=${1:-}
case $mode in
  guests | readonly | status) ;;
  *) echo "usage: $0 guests|readonly|status" >&2; exit 2 ;;
esac
repo="$(cd "$(dirname "$0")/.." && pwd)"
# PVE_SSH from the environment, else from .env (scripts/setup-bitwarden.sh).
if [[ -z "${PVE_SSH:-}" && -f "$repo/.env" ]]; then
  PVE_SSH=$(sed -n 's/^PVE_SSH="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$repo/.env")
fi
[[ -n "${PVE_SSH:-}" && "$PVE_SSH" != *tail0000* ]] \
  || { echo "Set PVE_SSH (e.g. root@192.168.50.10) or run scripts/setup-bitwarden.sh" >&2; exit 1; }
export PVE_SSH
pve_ssh=$PVE_SSH
token='tofu@pve!automation'

# Keep this list in step with docs/SAFETY.md.
privs="VM.Allocate VM.Audit VM.Clone VM.Config.CDROM VM.Config.CPU \
VM.Config.Cloudinit VM.Config.Disk VM.Config.HWType VM.Config.Memory \
VM.Config.Network VM.Config.Options VM.Migrate VM.PowerMgmt \
Datastore.AllocateSpace Datastore.Audit SDN.Use Sys.Audit"
# Read-only guest agent access (VM IPs, e.g. HAOS's). Proxmox 9 split it out
# of VM.Monitor; it's only added where the node knows the privilege.
optional_privs="VM.GuestAgent.Audit"

ssh -o BatchMode=yes "$pve_ssh" MODE="$mode" TOKEN="'$token'" PRIVS="'$privs'" OPTIONAL_PRIVS="'$optional_privs'" bash -s <<'REMOTE'
set -euo pipefail
# Add the optional privileges this Proxmox version has (any built-in role lists them).
known=$(pveum role list --output-format json)
for p in $OPTIONAL_PRIVS; do
  if grep -qF "$p" <<<"$known"; then PRIVS="$PRIVS $p"; fi
done
roles() {
  pveum acl list --output-format json \
    | python3 -c 'import json,sys; print(" ".join(sorted(a["roleid"] for a in json.load(sys.stdin) if a.get("ugid")==sys.argv[1] and a.get("path")=="/")) or "none")' "$1"
}
# A privilege-separated token only gets what both it AND its user have, so
# the user tofu@pve always gets the same role as the token.
set_role() { # $1 = role to have, $2 = role to drop
  pveum acl modify / --users tofu@pve --roles "$1"
  pveum acl modify / --tokens "$TOKEN" --roles "$1"
  pveum acl delete / --users tofu@pve --roles "$2" 2>/dev/null || true
  pveum acl delete / --tokens "$TOKEN" --roles "$2" 2>/dev/null || true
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
    set_role TofuGuests PVEAuditor
    ;;
  readonly)
    set_role PVEAuditor TofuGuests
    ;;
esac
echo "tofu@pve on /: $(roles tofu@pve)"
echo "$TOKEN on /: $(roles "$TOKEN")"
REMOTE
