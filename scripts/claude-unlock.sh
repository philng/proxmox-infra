#!/usr/bin/env bash
# Opens, closes or checks the Claude admin VM's unlock window from this
# computer (docs/CLAUDE-ADMIN.md). Your phone does the same with the
# "Unlock Claude" Shortcuts. The key can do nothing else on the node.
#
#   scripts/claude-unlock.sh               # open for 60 minutes
#   scripts/claude-unlock.sh 120           # ...for 120 (at most 240)
#   scripts/claude-unlock.sh node [20]     # node level, root included (at most 30)
#   scripts/claude-unlock.sh off           # close it now
#   scripts/claude-unlock.sh status
#   scripts/claude-unlock.sh --key         # make this computer's unlock key (once), print its public half
#
# The node is reached the way PVE_SSH in .env says (Tailscale or LAN).
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
key="$HOME/.ssh/claude-unlock"

if [[ "${1:-}" == --key ]]; then
  [[ -f "$key" ]] || ssh-keygen -q -t ed25519 -N "" -C "claude-unlock $(hostname -s)" -f "$key"
  cat "$key.pub"
  exit 0
fi
[[ -f "$key" ]] || { echo "No unlock key yet. Run scripts/claude-admin-setup.sh (it makes one and registers it)." >&2; exit 1; }

host=${PVE_SSH:-$("$repo/scripts/env-set.sh" PVE_SSH 2>/dev/null || true)}
host=${host#*@}
[[ -n "$host" ]] || { echo "PVE_SSH isn't set in .env (scripts/setup-bitwarden.sh)." >&2; exit 1; }

case "${1:-on}" in
  off | status) cmd=$1 ;;
  node) cmd="on ${2:-20} node" ;;
  on) cmd="on ${2:-60}" ;;
  [0-9]*) cmd="on $1" ;;
  -h | --help) sed -n '2,13p' "$0"; exit 0 ;;
  *) echo "usage: $0 [MINUTES | node [MINUTES] | off | status | --key]" >&2; exit 2 ;;
esac
exec ssh -o BatchMode=yes -o IdentitiesOnly=yes -i "$key" "claude-unlock@$host" "$cmd"
