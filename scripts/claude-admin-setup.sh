#!/usr/bin/env bash
# The Claude admin VM (VMID 190) from start to finish, from your computer.
# One command, safe to re-run: each step checks first and skips what's done,
# and asks before every change. See docs/CLAUDE-ADMIN.md.
#
#   scripts/claude-admin-setup.sh                         # everything
#   scripts/claude-admin-setup.sh --yes                   # don't ask (you've already said yes)
#   scripts/claude-admin-setup.sh --add-unlock-key NAME   # register another device's
#                                                         # unlock key (e.g. your phone's,
#                                                         # from the Shortcuts SSH action)
#
# Steps:
#   1. Turns the VM on in .env (TF_VAR_claude_admin_enabled) and hosts.yml.
#   2. The Debian image and your SSH keys on the node (playbooks/vm-media.yml).
#   3. tofu creates VM 190 on local-lvm (scripts/apply.sh: checked plan, asks).
#   4. Its LAN address into .env (CLAUDE_ADMIN_ADDRESS): the gate only lets
#      its keys in from there.
#   5. playbooks/claude-admin.yml: Claude's account and keys inside the VM.
#   6. The keys' public halves into Bitwarden (claude/node-public-key,
#      claude/root-window-public-key). The VM clones the public repo over
#      HTTPS, so GitHub needs no key (an old deploy key is removed).
#   7. This computer's unlock key, and the Bitwarden token a window hands
#      out (claude/window-bws-token: the proxmox-infra-claude machine
#      account's token, which only you can create, in the Bitwarden web app).
#   8. tofu again (refreshes the Bitwarden IDs), then the node's gate and
#      firewall, then the VM again.
#   9. Claude Code's sign-in and Remote Control's first-run questions. Needs you.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck disable=SC1091 # scripts/lib/ask.sh
. "$repo/scripts/lib/ask.sh"
yes=0
add_key=""
while (($#)); do
  case $1 in
    --yes | -y) yes=1 ;;
    --add-unlock-key) add_key=${2:?--add-unlock-key needs a device name}; shift ;;
    -h | --help) sed -n '2,29p' "$0"; exit 0 ;;
    *) echo "usage: $0 [--yes] [--add-unlock-key NAME]" >&2; exit 2 ;;
  esac
  shift
done

step() { printf '\n==> %s\n' "$*"; }
confirm() { ((yes)) && return 0; ask_yn "$1" N; }
env_get() { "$repo/scripts/env-set.sh" "$1"; }

# shellcheck disable=SC1091
source "$repo/scripts/load-secrets.sh"
project=$(bws-kit creds get BWS_PROJECT_ID)
bw_get() { bws-kit get "$1" -p "$project" 2>/dev/null || true; }
bw_set() { # key value note: creates it, or replaces it when the value differs
  [[ "$(bw_get "$1")" == "$2" ]] && { echo "    $1 is up to date."; return 0; }
  printf '%s' "$2" | bws-kit put "$1" --stdin -p "$project" >/dev/null
  echo "    Stored $1 ($3)"
}

# Adds or replaces "<name> <key>" in claude/unlock-keys.
add_unlock_key() { # name public-key
  local name=$1 pub=$2 current new
  [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "device names are letters, digits, - and _" >&2; exit 2; }
  [[ "$pub" =~ ^(ssh-ed25519|ecdsa-sha2-nistp256|ssh-rsa)\  ]] || { echo "that isn't an SSH public key" >&2; exit 2; }
  current=$(bw_get claude/unlock-keys)
  new=$(printf '%s\n' "$current" | awk -v n="$name" '$1 != n && NF' ; printf '%s %s\n' "$name" "$pub")
  bw_set claude/unlock-keys "$(printf '%s\n' "$new" | sed '/^$/d')" "unlock keys"
}

if [[ -n "$add_key" ]]; then
  step "Unlock key for $add_key"
  echo "    In Shortcuts, the \"Run script over SSH\" action makes its own key: tap"
  echo "    Authentication > SSH Key > Copy Public Key, then paste it here."
  pub=$(ask_value "Public key for $add_key" "" "scripts/claude-admin-setup.sh --add-unlock-key $add_key")
  add_unlock_key "$add_key" "$pub"
  echo "    Next: ansible-playbook playbooks/claude-gate.yml puts it on the node (after scripts/apply.sh refreshes the IDs)."
  exit 0
fi

PVE_SSH=${PVE_SSH:-$(env_get PVE_SSH)}
pve_host=${PVE_SSH#*@}
if [[ -z "${VIA_LAN:-}" ]]; then
  if [[ "$pve_host" == *.ts.net ]]; then VIA_LAN=0; else VIA_LAN=1; fi
fi
export VIA_LAN
vmid=$(sed -n 's/^claude_admin_vm_id: *//p' "$repo/ansible/inventory/group_vars/all/claude-admin.yml")
vm_name=$(sed -n 's/^claude_admin_hostname: *//p' "$repo/ansible/inventory/group_vars/all/claude-admin.yml")
domain=$(sed -n 's/^local_domain: *//p' "$repo/ansible/inventory/group_vars/all/dns.yml")
admin=$(sed -n 's/^admin_user: *//p' "$repo/ansible/inventory/group_vars/all/users.yml")
vm="$admin@$vm_name.$domain"
ca_dir=$(sed -n 's/^claude_admin_dir: *//p' "$repo/ansible/inventory/group_vars/all/claude-admin.yml")
ca_repo=$(sed -n 's/^claude_admin_repo: *//p' "$repo/ansible/inventory/group_vars/all/claude-admin.yml")
in_vm() { ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new "$vm" "$@"; }

run_playbook() { # playbook [args]
  local pb=$1
  shift
  echo "    -- $pb: preview"
  (cd "$repo/ansible" && ansible-playbook "playbooks/$pb.yml" "$@" --check --diff) \
    || echo "    The preview of $pb.yml failed (above). On a new VM that can be expected."
  if confirm "Apply $pb.yml?"; then
    (cd "$repo/ansible" && ansible-playbook "playbooks/$pb.yml" "$@" --diff)
  else
    echo "    Skipped $pb.yml."
  fi
}

# --- 1 --------------------------------------------------------------------------
step "1/9 Turned on in .env"
if [[ "$(env_get TF_VAR_claude_admin_enabled)" == true ]]; then
  echo "    TF_VAR_claude_admin_enabled is true."
elif confirm "Turn on the Claude admin VM (TF_VAR_claude_admin_enabled=true)?"; then
  "$repo/scripts/env-set.sh" TF_VAR_claude_admin_enabled true
  "$repo/scripts/setup-bitwarden.sh" # adds claude-admin to hosts.yml, skips what it has
else
  echo "Left off. Nothing else to do." && exit 0
fi

# --- 2, 3 -----------------------------------------------------------------------
step "2/9 The Debian image and your SSH keys"
run_playbook vm-media

step "3/9 VM $vmid"
if ssh -o BatchMode=yes "$PVE_SSH" "qm status $vmid" >/dev/null 2>&1; then
  echo "    VM $vmid exists."
else
  "$repo/scripts/apply.sh"
fi
ssh -o BatchMode=yes "$PVE_SSH" "qm status $vmid" >/dev/null 2>&1 \
  || { echo "VM $vmid doesn't exist yet; run this again once scripts/apply.sh has created it." >&2; exit 1; }

# --- 4 --------------------------------------------------------------------------
step "4/9 Its LAN address"
addr=$(python3 -I -c 'import socket,sys; print(socket.gethostbyname(sys.argv[1]))' "$vm_name.$domain" 2>/dev/null || true)
# macOS keeps an earlier "not found" for a while; ask the DNS server directly too.
if [[ -z "$addr" ]] && command -v dig >/dev/null; then
  addr=$(dig +short +time=3 +tries=1 A "$vm_name.$domain" | grep -E '^[0-9]+(\.[0-9]+){3}$' | head -n1 || true)
fi
if [[ -z "$addr" ]]; then
  echo "    $vm_name.$domain doesn't resolve yet. Reserve the VM's MAC in UniFi with the"
  echo "    name $vm_name (scripts/hosts.sh lists it), wait a minute, and run this again." >&2
  exit 1
fi
if [[ "$(env_get CLAUDE_ADMIN_ADDRESS)" != "$addr" ]]; then
  "$repo/scripts/env-set.sh" CLAUDE_ADMIN_ADDRESS "$addr"
  echo "    Saved $addr to .env as CLAUDE_ADMIN_ADDRESS."
else
  echo "    $addr"
fi

# --- 5, 6 -----------------------------------------------------------------------
step "5/9 Inside the VM: Claude's account and keys"
run_playbook claude-admin

step "6/9 The keys' public halves"
pub() { in_vm "sudo cat /home/claude/.ssh/$1.pub" | tr -d '\r'; }
node_pub=$(pub id_ed25519) root_pub=$(pub id_root_window)
bw_set claude/node-public-key "$node_pub" "the VM's key for the gate"
bw_set claude/root-window-public-key "$root_pub" "the VM's key for node windows"
# The VM used to clone over SSH with a read-only deploy key; it clones the
# public repo over HTTPS now, so that key goes.
slug=$(git -C "$repo" remote get-url origin | sed -E 's#(git@github.com:|https://github.com/)##; s#\.git$##')
old_title="claude-admin (read-only)"
if command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
  old_ids=$(gh api "repos/$slug/keys" --jq ".[] | select(.title == \"$old_title\") | .id")
  if [[ -n "$old_ids" ]] && confirm "Remove the VM's old deploy key (\"$old_title\") from $slug on GitHub? It isn't used any more."; then
    for id in $old_ids; do gh api -X DELETE "repos/$slug/keys/$id" >/dev/null; done
    echo "    Removed."
  fi
else
  echo "    If https://github.com/$slug/settings/keys still lists \"$old_title\", delete it: it isn't used any more."
fi

# --- 7 --------------------------------------------------------------------------
step "7/9 Unlock key and the window's Bitwarden token"
mac_pub=$("$repo/scripts/claude-unlock.sh" --key)
add_unlock_key "$(hostname -s | tr -c 'A-Za-z0-9_\n-' -)" "$mac_pub"
if [[ -n "$(bw_get claude/window-bws-token)" ]]; then
  echo "    claude/window-bws-token is there."
else
  echo "    In the Bitwarden web app: Secrets Manager > Machine accounts > New,"
  echo "    \"proxmox-infra-claude\", give it access to the proxmox-infra project,"
  echo "    then Access tokens > New. Paste the token here."
  tok=$(ask_secret "proxmox-infra-claude access token" claude/window-bws-token)
  [[ -n "$tok" ]] && bw_set claude/window-bws-token "$tok" "handed out only during a window"
  unset tok
fi
echo "    Your phone: add its Shortcuts key with scripts/claude-admin-setup.sh --add-unlock-key phone"

# --- 8 --------------------------------------------------------------------------
step "8/9 The Bitwarden IDs, the node's gate and firewall, the VM again"
"$repo/scripts/apply.sh"
run_playbook claude-gate
run_playbook firewall
run_playbook claude-admin

# The clone must be there before Claude Code can run in it. Say why it isn't.
if ! in_vm "sudo test -d $ca_dir/.git"; then
  if ! err=$(in_vm "sudo -iu claude git ls-remote $(printf %q "$ca_repo") HEAD" 2>&1 >/dev/null); then
    echo "    The VM has no copy of the repo: it can't reach $ca_repo." >&2
    echo "    $err" >&2
    echo "    Check the VM's internet access, then run this script again." >&2
  else
    echo "    The VM has no copy of the repo: claude-admin.yml wasn't applied. Run this" >&2
    echo "    script again and answer y to \"Apply claude-admin.yml?\"." >&2
  fi
  exit 1
fi

# Claude's way to the node: its key, through the gate, from the VM's address.
echo "    Checking that the VM reaches the node's gate..."
if gate_err=$(in_vm "sudo -iu claude timeout 20 ssh -o BatchMode=yes node status" 2>&1); then
  echo "    The gate answers."
else
  node_host=$(in_vm "sudo -iu claude ssh -G node" | awk '$1 == "hostname" {print $2}')
  if ! in_vm "timeout 5 bash -c 'exec 3<>/dev/tcp/$node_host/22'" 2>/dev/null; then
    echo "    The VM can't open a connection to the node ($node_host, port 22): the" >&2
    echo "    traffic is dropped on the way. Check UniFi lets the VM's network reach the" >&2
    echo "    node's LAN address on TCP 22, and that the node's firewall has the VM's" >&2
    echo "    address (CLAUDE_ADMIN_ADDRESS in .env; re-run with y to firewall.yml)." >&2
  else
    echo "    The VM reaches the node, but the gate turned it away:" >&2
    echo "    $gate_err" >&2
    echo "    Check claude-gate.yml was applied with the VM's address (CLAUDE_ADMIN_ADDRESS)" >&2
    echo "    and its key (claude/node-public-key in Bitwarden)." >&2
  fi
  exit 1
fi

# --- 9 --------------------------------------------------------------------------
step "9/9 Claude Code's sign-in and Remote Control"
as_claude() { printf 'sudo -iu claude sh -c %q' "cd $ca_dir && $*"; }
if in_vm "sudo test -f /home/claude/.claude/.credentials.json"; then
  echo "    Claude Code is signed in."
else
  echo "    Opens a sign-in link: open it, sign in, and paste the code back here."
  ask_person "Claude Code's sign-in on the Claude admin VM (a link to open and a code to paste)"
  ssh -t "$vm" "$(as_claude 'claude auth login')"
fi
in_vm "sudo systemctl start claude-remote-control" || true
sleep 15
if ! in_vm "sudo systemctl is-active --quiet claude-remote-control"; then
  echo "    Running it here once: answer y to trusting the folder and y to Remote Control,"
  echo "    wait for the session URL, then press Ctrl+C."
  ask_person "Remote Control's two first-run questions on the Claude admin VM"
  in_vm "sudo systemctl stop claude-remote-control" || true
  ssh -t "$vm" "$(as_claude 'claude remote-control --name "Proxmox admin"')" || true
  in_vm "sudo systemctl restart claude-remote-control"
  sleep 15
  in_vm "sudo systemctl is-active --quiet claude-remote-control" \
    || { echo "    Still not running. Logs: ssh $vm sudo journalctl -u claude-remote-control" >&2; exit 1; }
fi
echo "    Running. It's \"Proxmox admin\" in the session list at claude.ai/code and in the Claude app."
echo
echo "Done. Try it: scripts/claude-unlock.sh, then ask it for a dry run."
