#!/usr/bin/env bash
# The workout container (CT 103) from start to finish: Speediance MCP and
# Claude Code, reachable from claude.ai and the Claude app through Remote
# Control. One command, safe to re-run: each step checks first and skips
# what's already done. See docs/WORKOUT.md.
#
#   scripts/workout-setup.sh            # everything, asking before each change
#   scripts/workout-setup.sh --yes      # don't ask (you've already said yes)
#   scripts/workout-setup.sh --import FILE   # coaching memory to import (JSON)
#
# Steps:
#   1. Bitwarden: asks for your Speediance email and password if they aren't
#      there yet (scripts/setup-bitwarden.sh, which skips what it has), and
#      stores the coaching memory to import (the GM Manager export) as
#      speediance/coaching-import. It finds that file itself: --import FILE,
#      else coaching-import.json in ansible/files/apps/workout/ or your
#      Downloads folder (the newest one). Once it's in Bitwarden the file
#      isn't needed any more, even to rebuild.
#   2. tofu: creates CT 103 on local-lvm (scripts/apply.sh: checked plan,
#      asks before applying). Also refreshes the Bitwarden IDs Ansible reads.
#   3. Ansible, each previewed with --check first: the container basics
#      (lxc-guests, users, tailscale, firewall), then playbooks/workout.yml
#      (speediance-mcp, its Speediance sign-in, the coaching memory import,
#      Claude Code, backups, the Remote Control service).
#   4. Claude Code's sign-in, if it hasn't been done: it prints a link, you
#      open it and paste the code back. Needs you; nothing can do this for you.
#   5. Remote Control: starts the service. The very first time, Claude Code
#      asks two questions only a person can answer (trust the folder, turn
#      Remote Control on); the script runs it in your terminal for that once.
#
# PVE_SSH comes from .env (LAN IP or Tailscale name) unless set. Ansible
# reaches the node the same way PVE_SSH does (VIA_LAN=0 for a *.ts.net name,
# VIA_LAN=1 otherwise), so it uses the address whose host key this computer
# already trusts. Set VIA_LAN yourself to override.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck disable=SC1091 # scripts/lib/ask.sh
. "$repo/scripts/lib/ask.sh"
vmid=${WORKOUT_VMID:-103}
user=coach
dir=/home/coach/workout
yes=0
import_file=
while (($#)); do
  case $1 in
    --yes | -y) yes=1 ;;
    --import) import_file=${2:?--import needs a file}; shift ;;
    -h | --help) sed -n '2,34p' "$0"; exit 0 ;;
    *) echo "usage: $0 [--yes] [--import FILE]" >&2; exit 2 ;;
  esac
  shift
done

step() { printf '\n==> %s\n' "$*"; }
confirm() { # question
  ((yes)) && return 0
  ask_yn "$1" N
}

# shellcheck disable=SC1091
source "$repo/scripts/load-secrets.sh"
if [[ -z "${PVE_SSH:-}" && -f "$repo/.env" ]]; then
  PVE_SSH=$(sed -n 's/^PVE_SSH="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$repo/.env")
fi
[[ -n "${PVE_SSH:-}" && "$PVE_SSH" != *tail0000* ]] \
  || { echo "Set PVE_SSH (e.g. root@192.168.1.200) or run scripts/setup-bitwarden.sh" >&2; exit 1; }

# Ansible goes the same way as PVE_SSH: otherwise it may pick the other
# address (Tailscale vs LAN), whose host key isn't in known_hosts yet.
pve_host=${PVE_SSH#*@}
if [[ -z "${VIA_LAN:-}" ]]; then
  if [[ "$pve_host" == *.ts.net ]]; then VIA_LAN=0; else VIA_LAN=1; fi
fi
export VIA_LAN
ssh -o BatchMode=yes -o ConnectTimeout=10 "$PVE_SSH" true \
  || { echo "Can't log in to $PVE_SSH with your SSH key (see the error above). scripts/doctor.sh shows the fix." >&2; exit 1; }

# Runs a command inside the container as the coach account, on the node.
in_ct() { ssh -o BatchMode=yes "$PVE_SSH" "pct exec $vmid -- $*"; }
# The same with your terminal attached, for the prompts that need you.
in_ct_tty() { ssh -t "$PVE_SSH" "pct exec $vmid -- $*"; }
as_coach() { printf 'runuser -u %s -- sh -c %q' "$user" "cd $dir && $*"; }

ids="$repo/ansible/inventory/group_vars/all/bitwarden_ids.yml"
has_speediance_ids() {
  [[ -f "$ids" ]] && python3 -I - "$ids" "${want_ids[@]}" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
keys = sys.argv[2:]
try:
    import yaml
    block = (yaml.safe_load(text) or {}).get("bitwarden_ids", {}).get("speediance") or {}
    ok = all(block.get(k) for k in keys)
except ImportError:  # no PyYAML: tofu's yamlencode puts each key on its own line
    m = re.search(r'(?m)^( *)"?speediance"?:\s*\n((?:\1 +.*\n?)*)', text)
    uuid = r'"?[0-9a-f]{8}-[0-9a-f-]{27}"?'
    ok = bool(m) and all(re.search(rf'(?m)^ +"?{k}"?: {uuid}\s*$', m.group(2)) for k in keys)
sys.exit(0 if ok else 1)
PY
}

# --- 1. Bitwarden --------------------------------------------------------------
step "1/5 Speediance sign-in in Bitwarden"
keys=$(bws-kit keys -p "$(bws-kit creds get BWS_PROJECT_ID)" 2>/dev/null || true)
if grep -qxF speediance/email <<<"$keys" && grep -qxF speediance/password <<<"$keys"; then
  echo "    speediance/email and speediance/password are there."
else
  echo "    scripts/setup-bitwarden.sh asks for them (and skips everything it already has)."
  "$repo/scripts/setup-bitwarden.sh"
fi

want_ids=(email password)
keys=$(bws-kit keys -p "$(bws-kit creds get BWS_PROJECT_ID)" 2>/dev/null || true)
if grep -qxF speediance/coaching-import <<<"$keys"; then
  echo "    speediance/coaching-import (coaching memory to import) is there."
else
  if [[ -z "$import_file" ]]; then
    newest=
    for f in "$HOME"/Downloads/coaching-import*.json; do
      [[ -f "$f" && ( -z "$newest" || "$f" -nt "$newest" ) ]] && newest=$f
    done
    for f in "$repo/ansible/files/apps/workout/coaching-import.json" "$newest"; do
      [[ -n "$f" && -f "$f" ]] && { import_file=$f; break; }
    done
  fi
  if [[ -n "$import_file" ]]; then
    # Checked and minified first (Bitwarden takes up to 25,000 characters).
    value=$(python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert isinstance(d, dict) and any(k in d for k in ("facts", "marks", "preferences")), "not a coaching-import file"
print(json.dumps(d, ensure_ascii=False, separators=(",", ":")))' "$import_file") \
      || { echo "$import_file isn't a coaching-import file (docs/WORKOUT.md)." >&2; exit 1; }
    ((${#value} <= 25000)) || { echo "$import_file is too big for Bitwarden (${#value} > 25,000 characters)." >&2; exit 1; }
    SETUP_VALUE="$value" bws-kit ensure speediance/coaching-import --value-env SETUP_VALUE \
      -p "$(bws-kit creds get BWS_PROJECT_ID)" \
      --note "Coaching memory for speediance-mcp, imported by playbooks/workout.yml (docs/WORKOUT.md)." >/dev/null
    unset value
    echo "    Stored $import_file as speediance/coaching-import. You can delete the file."
  else
    echo "    No coaching memory to import (no --import, and no coaching-import.json in"
    echo "    ansible/files/apps/workout/ or ~/Downloads). Skipping; run this again with it later."
  fi
fi
grep -qxF speediance/coaching-import <<<"$(bws-kit keys -p "$(bws-kit creds get BWS_PROJECT_ID)" 2>/dev/null || true)" \
  && want_ids+=(coaching_import)

# --- 2. tofu -------------------------------------------------------------------
step "2/5 The container (CT $vmid) and the Bitwarden IDs"
if ssh -o BatchMode=yes "$PVE_SSH" "pct status $vmid" >/dev/null 2>&1 && has_speediance_ids; then
  echo "    CT $vmid exists and Ansible knows the Speediance secrets."
else
  "$repo/scripts/apply.sh"
fi
ssh -o BatchMode=yes "$PVE_SSH" "pct status $vmid" >/dev/null 2>&1 \
  || { echo "CT $vmid doesn't exist yet; run this again once scripts/apply.sh has created it." >&2; exit 1; }
grep -qE '^ {12}workout:' "$repo/ansible/inventory/hosts.yml" 2>/dev/null \
  || "$repo/scripts/setup-bitwarden.sh" # adds new containers to hosts.yml

# --- 3. Ansible ----------------------------------------------------------------
step "3/5 Inside the container (previews first, then asks)"
run_playbook() { # playbook [args]
  local pb=$1
  shift
  echo "    -- $pb: preview (VIA_LAN=$VIA_LAN)"
  local log
  log=$(mktemp)
  if ! (cd "$repo/ansible" && ansible-playbook "playbooks/$pb.yml" "$@" --check --diff) 2>&1 | tee "$log"; then
    if grep -q 'UNREACHABLE!' "$log"; then
      rm -f "$log"
      echo "    Ansible couldn't reach a host (above), so nothing was applied. scripts/doctor.sh shows the fix." >&2
      exit 1
    fi
    # On a brand-new container a preview can fail where a task needs an
    # earlier task's real result (a package that isn't installed yet).
    echo "    The preview of $pb.yml failed (above). On a new container that can be expected."
  fi
  rm -f "$log"
  if confirm "Apply $pb.yml?"; then
    (cd "$repo/ansible" && ansible-playbook "playbooks/$pb.yml" "$@" --diff)
  else
    echo "    Skipped $pb.yml."
  fi
}
run_playbook lxc-guests --limit workout
run_playbook users --limit workout
run_playbook tailscale --limit workout
run_playbook firewall
run_playbook workout

# --- 4. Claude Code sign-in -----------------------------------------------------
step "4/5 Claude Code sign-in"
if in_ct test -f /home/$user/.claude/.credentials.json; then
  echo "    Claude Code is signed in."
else
  echo "    Opens a sign-in link: open it on any device, sign in to your Claude"
  echo "    account (the one with Claude Code), and paste the code back here."
  ask_person "Claude Code's sign-in in CT $vmid (a link to open and a code to paste)"
  in_ct_tty "$(as_coach 'claude auth login')"
fi

# --- 5. Remote Control ----------------------------------------------------------
step "5/5 Remote Control"
in_ct systemctl start claude-remote-control || true
sleep 15
if in_ct systemctl is-active --quiet claude-remote-control; then
  echo "    Running. It's \"Workout coach\" in the session list at claude.ai/code and in the Claude app."
else
  echo "    It didn't stay up; usually that's the one-time questions. Its last lines:"
  in_ct journalctl -u claude-remote-control -n 5 --no-pager -o cat || true
  echo
  echo "    Running it here once: answer y to trusting $dir and y to Remote Control,"
  echo "    wait for the session URL, then press Ctrl+C."
  ask_person "Remote Control's two first-run questions in CT $vmid"
  in_ct systemctl stop claude-remote-control || true
  in_ct_tty "$(as_coach 'claude remote-control --name "Workout coach"')" || true
  in_ct systemctl restart claude-remote-control
  sleep 15
  if in_ct systemctl is-active --quiet claude-remote-control; then
    echo "    Running now."
  else
    echo "    Still not running. Logs: ssh $PVE_SSH pct exec $vmid -- journalctl -u claude-remote-control" >&2
    exit 1
  fi
fi

echo
echo "Done. Left for you (docs/WORKOUT.md): add this machine to your Workout project,"
echo "and disconnect GM Manager once you've checked the import."
