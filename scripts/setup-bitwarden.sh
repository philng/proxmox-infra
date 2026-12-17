#!/usr/bin/env bash
# Sets up the Bitwarden side of this repo. Safe to re-run: it only adds
# what's missing and never overwrites an existing secret.
#
#   scripts/setup-bitwarden.sh          # US cloud (bitwarden.com)
#   scripts/setup-bitwarden.sh --eu     # EU cloud (bitwarden.eu)
#   scripts/setup-bitwarden.sh --node pve.tail1234.ts.net
#                                       # switch the node address in .env,
#                                       # e.g. from LAN IP to Tailscale
#
# Only these steps need the Bitwarden web app, once (docs/BITWARDEN.md):
#   1. an organization with Secrets Manager turned on (the free plan is fine)
#   2. a machine account with an access token
# This script does everything else, through bws-kit (scripts/install-tool.sh):
#   - asks for the access token and saves it to .env (mode 600), and for a
#     new one if Bitwarden refuses the saved token (revoked or expired)
#   - creates the "proxmox-infra" project (the machine account gets access
#     to projects it creates) and saves its ID and the organization ID to .env
#   - generates tofu/state-passphrase
#   - asks for the node's address (LAN IP until it's on Tailscale) and saves
#     it to .env as the API URL, PVE_SSH and tofu's SSH address
#   - stores proxmox/api-token: creates the read-only Proxmox token on the
#     node over SSH (PVE_SSH), or asks you to paste it if SSH doesn't work
#   - asks for the Tailscale OAuth client (Enter skips; re-run to add it later)
#   - fills in your tailnet name and your Tailscale login (the policy owner)
#     from the Tailscale app on this computer
#     (ansible/inventory/group_vars/all/tailscale.yml and the Proxmox URL)
#   - asks for your personal API key (Enter skips), for scripts/vault-logins.sh
#   - offers to copy logins and recovery keys into your vault when they changed
#   - asks once whether to create the Home Assistant OS and Fedora VMs, saves
#     the answers to .env (TF_VAR_haos_enabled, TF_VAR_fedora_enabled) and
#     turns fedora (and claude-admin, TF_VAR_claude_admin_enabled) on or off
#     in ansible/inventory/hosts.yml to match
#   - adds containers the repo defines (e.g. tandoor) to your hosts.yml
#   - asks for the USDA FoodData Central key for Tandoor (Enter skips)
#   - asks for your Speediance email and password for speediance-mcp (Enter skips)
#   - restores ansible/inventory/group_vars/all/home.yml (your addresses and
#     the guests' MACs, git-ignored) from Bitwarden, or once from the repo's
#     history, and keeps Bitwarden's copy (home/settings) up to date
#   - where unifi-infra is set up too, runs scripts/share-bitwarden-token.sh:
#     one machine account (proxmox-infra) for both repos
#   - starts the lists of devices that may reach the hardened node with this
#     computer's tailnet name (TF_VAR_tailscale_pve_ssh_devices and
#     TF_VAR_tailscale_pve_web_devices, docs/TAILSCALE.md)
#
# --replace-tailscale-oauth asks for a new Tailscale OAuth client ID and
# secret and replaces the stored ones (for a credential with more scopes).
set -euo pipefail

eu=0
node=""
replace_ts_oauth=0
while (($#)); do
  case $1 in
    --eu) eu=1 ;;
    --replace-tailscale-oauth) replace_ts_oauth=1 ;;
    --node) node=${2:?--node needs an address}; shift ;;
    -h | --help) sed -n '2,/^set -e/{/^#/p;}' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo"
env_file="$repo/.env"
project_name="proxmox-infra"

# shellcheck disable=SC1091 # scripts/lib/ask.sh
. "$repo/scripts/lib/ask.sh"
die() { echo "ERROR: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }
export PATH="$PATH:$HOME/.local/bin" BWS_KIT_SERVICE=proxmox-infra BWS_KIT_ENV_FILE="$env_file"
for cmd in bws-kit bws jq python3; do
  command -v "$cmd" >/dev/null || die "$cmd not found. Run scripts/bootstrap.sh first."
done

# --- .env helpers ----------------------------------------------------------
[[ -f "$env_file" ]] || cp .env.example "$env_file"
chmod 600 "$env_file"

env_get() { # value of KEY in .env, empty if unset or still the example value
  python3 -I - "$env_file" "$1" <<'PY'
import re, sys
path, key = sys.argv[1], sys.argv[2]
for line in open(path):
    m = re.match(r'\s*' + re.escape(key) + r'="?([^"\n]*)"?\s*$', line)
    if m:
        v = m.group(1)
        print("" if re.fullmatch(r"[0x.:=-]*|0\.0{8}-.*", v) else v)
        break
PY
}

env_set() { # set KEY=VALUE in .env, replacing an existing (or commented) line
  ENV_VALUE="$2" python3 -I - "$env_file" "$1" <<'PY'
import os, re, sys
path, key, value = sys.argv[1], sys.argv[2], os.environ["ENV_VALUE"]
lines = open(path).read().splitlines()
new = f'{key}="{value}"'
pat = re.compile(r'\s*#?\s*' + re.escape(key) + r'=')
for i, line in enumerate(lines):
    if pat.match(line):
        lines[i] = new
        break
else:
    lines.append(new)
open(path, "w").write("\n".join(lines) + "\n")
PY
}

# --- 1. Region, access token and project ----------------------------------
# bws-kit keeps BWS_ACCESS_TOKEN, BWS_PROJECT_ID and BWS_SERVER_URL in .env,
# asks for the token (or a new one, if Bitwarden refuses the saved one) and
# creates the project if it's missing.
if ((eu)); then
  env_set BW_API_URL "https://api.bitwarden.eu"
  env_set BW_IDENTITY_API_URL "https://identity.bitwarden.eu"
fi
# Read them from .env only, not from a shell that sourced an older .env.
unset BWS_ACCESS_TOKEN BWS_PROJECT_ID BWS_SERVER_URL
step "Bitwarden access token and project"
echo "    (the token: Secrets Manager > Machine accounts > $project_name > Access tokens)"
login=(bws-kit login --project "$project_name")
((eu)) && login+=(--eu)
# Without a terminal bws-kit can't ask for a new token, so it fails at once
# (instead of waiting) when the saved one doesn't work.
if ask_can_prompt; then login_in=/dev/tty; else login_in=/dev/null; fi
"${login[@]}" <"$login_in" || die "bws-kit login failed. If it says 404, see docs/BITWARDEN.md (machine account access)."
BWS_ACCESS_TOKEN=$(bws-kit creds get BWS_ACCESS_TOKEN)
project_id=$(bws-kit creds get BWS_PROJECT_ID)
server_url=$(bws-kit creds get BWS_SERVER_URL)
export BWS_ACCESS_TOKEN
[[ -n "$server_url" ]] && export BWS_SERVER_URL="$server_url"

# --- Tailnet name and Proxmox endpoint (not secret) ------------------------
ts_cli=$(command -v tailscale || true)
mac_cli=/Applications/Tailscale.app/Contents/MacOS/Tailscale
[[ -z "$ts_cli" && -x "$mac_cli" ]] && ts_cli=$mac_cli
suffix=""
if [[ -n "$ts_cli" ]]; then
  suffix=$("$ts_cli" status --json 2>/dev/null | jq -r '.MagicDNSSuffix // empty' || true)
fi
# Saved to .env, not git (Ansible reads TAILSCALE_TAILNET from there).
if [[ -n "$suffix" && "$(env_get TAILSCALE_TAILNET)" != "$suffix" ]]; then
  env_set TAILSCALE_TAILNET "$suffix"
  step "Tailnet is $suffix (saved to .env as TAILSCALE_TAILNET)"
fi

# --- Your Tailscale login (the tailnet policy only lets this login in) ------
# Read from the Tailscale app on this computer, confirmed once, saved to .env
# as TF_VAR_tailscale_owner (not git). Re-running keeps it unless it changed.
ts_login=""
if [[ -n "$ts_cli" ]]; then
  ts_login=$("$ts_cli" status --json 2>/dev/null \
    | jq -r '(.Self.UserID | tostring) as $id | .User[$id].LoginName // empty' || true)
fi
ts_owner=$(env_get TF_VAR_tailscale_owner)
if [[ -n "$ts_login" && "$ts_owner" == "$ts_login" ]]; then
  step "Tailscale login is $ts_owner"
elif [[ -n "$ts_login" ]]; then
  step "Tailscale login"
  [[ -n "$ts_owner" ]] && echo "    .env has $ts_owner, but this computer is signed in as $ts_login."
  if ask_yn "Use $ts_login as the tailnet policy owner?" Y; then
    env_set TF_VAR_tailscale_owner "$ts_login"
    echo "    Saved to .env as TF_VAR_tailscale_owner."
  fi
elif [[ -z "$ts_owner" ]]; then
  step "Tailscale login"
  echo "    The Tailscale app isn't signed in on this computer, so type your login"
  echo "    exactly as the admin console's Users page shows it (e.g. you@gmail.com)."
  ans=""
  if ask_can_prompt; then
    read -r -p "    Tailscale login (Enter to skip): " ans </dev/tty # ask-guarded
  else
    echo "    No terminal, so not asking. Add it with scripts/env-set.sh TF_VAR_tailscale_owner <login>."
  fi
  if [[ "$ans" == *@* ]]; then
    env_set TF_VAR_tailscale_owner "$ans"
    echo "    Saved to .env as TF_VAR_tailscale_owner."
  else
    echo "    Skipped. tofu won't write the tailnet policy until it's set; re-run this script."
  fi
fi
unset ts_login ts_owner

# --- Devices that may reach the hardened node (tag:pve) ----------------------
# Only used once TF_VAR_tailscale_harden=true. Starts with this computer;
# add your phone with scripts/env-set.sh (the hint lists your phones).
ts_self=""
if [[ -n "$ts_cli" ]]; then
  ts_self=$("$ts_cli" status --json 2>/dev/null | jq -r '.Self.HostName // empty' || true)
fi
if [[ -n "$ts_self" ]]; then
  for var in TF_VAR_tailscale_pve_ssh_devices TF_VAR_tailscale_pve_web_devices; do
    if [[ -z "$(env_get "$var")" ]]; then
      env_set "$var" "$ts_self"
      step "$ts_self may reach the hardened node (saved to .env as $var)"
    fi
  done
  if [[ "$(env_get TF_VAR_tailscale_pve_ssh_devices)" != *,* ]]; then
    phones=$("$ts_cli" status --json 2>/dev/null \
      | jq -r '.Self.UserID as $me | [.Peer[]? | select(.UserID == $me and (.OS == "iOS" or .OS == "android")) | .HostName] | join(" ")' || true)
    if [[ -n "$phones" ]]; then
      echo "    To unlock Claude from your phone, add it to the node's SSH list:"
      echo "    scripts/env-set.sh TF_VAR_tailscale_pve_ssh_devices \"$(env_get TF_VAR_tailscale_pve_ssh_devices),<one of: $phones>\""
    fi
  fi
fi
unset ts_self phones

# Proxmox answers /api2/json/version with 401 when reachable and not logged in.
api_status() { # $1 = host, $2 = extra curl flag (-k or empty)
  # shellcheck disable=SC2086
  curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 $2 "https://$1:8006/api2/json/version" || true
}
node_ok() { # checks a host and records whether its certificate is trusted
  local code
  [[ "$1" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "    '$1' isn't an IP address or host name." >&2; return 1; }
  code=$(api_status "$1" "")
  if [[ "$code" =~ ^(200|401)$ ]]; then
    env_set PROXMOX_VE_INSECURE "false"
    return 0
  fi
  code=$(api_status "$1" -k)
  if [[ "$code" =~ ^(200|401)$ ]]; then
    env_set PROXMOX_VE_INSECURE "true"
    echo "    $1 answers with a self-signed certificate; set PROXMOX_VE_INSECURE=true."
    return 0
  fi
  echo "    Can't reach the Proxmox API at https://$1:8006/ (is the IP right, and are you on that network?)." >&2
  return 1
}
endpoint_host() { sed -E 's#^https?://([^:/]+).*#\1#' <<<"$1"; }

save_node() {
  env_set PROXMOX_VE_ENDPOINT "https://$1:8006/"
  env_set PVE_SSH "root@$1"
  env_set TF_VAR_proxmox_ssh_address "$1"
  echo "    Saved $1 to .env (API URL, PVE_SSH, tofu SSH address)"
  # Ansible's LAN fallback address, in the (git-ignored) inventory.
  local inv="$repo/ansible/inventory/hosts.yml"
  if [[ "$1" =~ ^[0-9.]+$ ]]; then
    [[ -f "$inv" ]] || cp "$repo/ansible/inventory/hosts.yml.example" "$inv"
    sed -i.bak -E "s/^(    pve_lan: ).*/\1$1/" "$inv" && rm -f "$inv.bak"
    echo "    Saved $1 as pve_lan in ansible/inventory/hosts.yml"
  fi
}
if [[ -n "$node" ]]; then
  step "Node address"
  node_ok "$node" || die "not saving $node"
  save_node "$node"
fi

endpoint=$(env_get PROXMOX_VE_ENDPOINT)
if [[ -n "$endpoint" && "$endpoint" != *tail0000* ]] && ! node_ok "$(endpoint_host "$endpoint")"; then
  echo "    The address in .env doesn't work; asking again."
  endpoint=""
fi
if [[ -z "$endpoint" || "$endpoint" == *tail0000* ]]; then
  step "Proxmox node address"
  # Offer the MagicDNS name only if the node is already on the tailnet.
  default=""
  if [[ -n "$suffix" ]] && "$ts_cli" status --json 2>/dev/null \
    | jq -e --arg n "pve.$suffix." '[.Peer[]? | select(.DNSName == $n)] | length > 0' >/dev/null; then
    default="pve.$suffix"
  fi
  ask_can_prompt || ask_stop "the Proxmox node's address" \
    "Re-run with --node <LAN IP or Tailscale name>${default:+ (e.g. --node $default)}."
  while :; do
    read -r -p "Node address: LAN IP, or its Tailscale name once joined [${default:-e.g. 192.0.2.10}]: " host </dev/tty # ask-guarded
    host=${host:-$default}
    host=$(endpoint_host "$host") # accept a pasted URL too
    node_ok "$host" && break
  done
  save_node "$host"
fi
# --- VMs: Home Assistant OS and Fedora -------------------------------------
# Asked once each; the answer is saved to .env (TF_VAR_haos_enabled,
# TF_VAR_fedora_enabled), so tofu creates the VM on the next apply. Change
# an answer later with scripts/env-set.sh. Then the fedora entry in
# ansible/inventory/hosts.yml is turned on or off to match. Safe to re-run.
vm_choice() { # $1 = variable, $2 = question
  local cur ans
  cur=$(env_get "$1")
  [[ "$cur" == true || "$cur" == false ]] && return 0
  ask_can_prompt || ask_stop "an answer: $2" "Set it with scripts/env-set.sh $1 true (or false), then re-run."
  read -r -p "    $2 [Y/n] " ans </dev/tty # ask-guarded
  if [[ "$ans" =~ ^[Nn] ]]; then env_set "$1" false; else env_set "$1" true; fi
  echo "    Saved to .env as $1."
}
if [[ -z "$(env_get TF_VAR_haos_enabled)" || -z "$(env_get TF_VAR_fedora_enabled)" ]]; then
  step "VMs"
  vm_choice TF_VAR_haos_enabled "Create the Home Assistant OS VM?"
  vm_choice TF_VAR_fedora_enabled "Create the Fedora CoreOS VM (set up by machine-setup)?"
fi
inv_file="$repo/ansible/inventory/hosts.yml"
[[ -f "$inv_file" ]] || cp "$repo/ansible/inventory/hosts.yml.example" "$inv_file"
inv_msg=$(python3 -I - "$inv_file" \
  "fedora=$(env_get TF_VAR_fedora_enabled)" "claude-admin=$(env_get TF_VAR_claude_admin_enabled)" <<'PY'
import re, sys
path = sys.argv[1]
lines = open(path).read().splitlines()
msgs = []
for arg in sys.argv[2:]:
    name, value = arg.split("=", 1)
    enabled = value == "true"
    var = "TF_VAR_" + name.replace("-", "_") + "_enabled"
    entry = f"            {name}: {{}}"
    active = re.compile(rf"^ {{12}}{re.escape(name)}:")
    out, i, changed = [], 0, False
    while i < len(lines):
        line = lines[i]
        if active.match(line):
            # An active entry, maybe with its own settings below it.
            j = i + 1
            while j < len(lines) and re.match(r"^ {14}\S", lines[j]):
                j += 1
            if enabled:
                out.append(entry)
                changed |= lines[i:j] != [entry]
            else:
                out.append(f"            # {name}: {{}}  (off: {var} isn't true)")
                changed = True
            i = j
            continue
        if enabled and re.match(rf"^ {{12}}#\s*{re.escape(name)}:", line):
            # An older commented-out entry and its commented settings: dropped.
            i += 1
            while i < len(lines) and re.match(r"^ {12}#\s+ansible_host:", lines[i]):
                i += 1
            changed = True
            continue
        out.append(line)
        i += 1
    if enabled and not any(active.match(l) for l in out):
        for k, l in enumerate(out):
            if re.match(r"^ {8}vms:\s*$", l) and k + 1 < len(out) and re.match(r"^ {10}hosts:\s*$", out[k + 1]):
                out.insert(k + 2, entry)
                changed = True
                break
        else:
            print(f"WARN: couldn't find the vms group in hosts.yml; add '{name}: {{}}' under vms > hosts.")
            continue
    if changed:
        lines = out
        msgs.append(name + " is " + ("on" if enabled else "off"))
if msgs:
    open(path, "w").write("\n".join(lines) + "\n")
    print(", ".join(msgs) + " in ansible/inventory/hosts.yml")
PY
)
[[ -n "$inv_msg" ]] && step "$inv_msg"
unset inv_msg

# Containers the repo defines (hosts.yml.example) but your hosts.yml lacks,
# e.g. tandoor after it was added: copied over with their VMID. Existing
# entries are never changed. Safe to re-run.
lxc_msg=$(python3 -I - "$inv_file" "$repo/ansible/inventory/hosts.yml.example" <<'PY'
import re, sys
path, example = sys.argv[1], sys.argv[2]

def lxc_hosts(lines):
    """(name, vmid, index of the last line of the lxc hosts block) from hosts.yml text."""
    found, end, in_lxc, in_hosts, name = [], None, False, False, None
    for i, l in enumerate(lines):
        if re.match(r"^ {8}\S", l):
            in_lxc, in_hosts = l.strip() == "lxc:", False
            continue
        if in_lxc and re.match(r"^ {10}hosts:\s*$", l):
            in_hosts, end = True, i
            continue
        if in_lxc and re.match(r"^ {10}\S", l):
            in_hosts = False
            continue
        if in_hosts:
            m = re.match(r"^ {12}([a-z0-9_-]+):", l)
            if m:
                name = m.group(1)
                found.append([name, None])
                end = i
            v = re.match(r"^ {14}proxmox_vmid:\s*(\d+)", l)
            if v and found:
                found[-1][1] = v.group(1)
            if re.match(r"^ {14}\S", l):
                end = i
    return found, end

lines = open(path).read().splitlines()
mine, end = lxc_hosts(lines)
theirs, _ = lxc_hosts(open(example).read().splitlines())
have = {n for n, _ in mine}
new = [(n, v) for n, v in theirs if n not in have and v]
if not new:
    sys.exit(0)
if end is None:
    print("WARN: couldn't find the lxc hosts in hosts.yml; add " + ", ".join(n for n, _ in new) + " from hosts.yml.example.")
    sys.exit(0)
add = []
for n, v in new:
    add += [f"            {n}:", f"              proxmox_vmid: {v}"]
lines[end + 1:end + 1] = add
open(path, "w").write("\n".join(lines) + "\n")
print("Added " + ", ".join(n for n, _ in new) + " to ansible/inventory/hosts.yml")
PY
)
[[ -n "$lxc_msg" ]] && step "$lxc_msg"
unset lxc_msg

# A PVE_SSH given on the command line wins; otherwise use the one in .env.
if [[ -z "${PVE_SSH:-}" || -n "$node" ]]; then
  PVE_SSH=$(env_get PVE_SSH)
  [[ "$PVE_SSH" == *tail0000* ]] && PVE_SSH=""
fi

# --- Organization ID (the tofu provider needs it) ---------------------------
org_id=$(bws project list --output json \
  | jq -r --arg id "$project_id" '[.[] | select(.id == $id)][0].organizationId // empty') || true
[[ -n "$org_id" ]] || die "can't see the $project_name project (bws-kit doctor -p $project_name)"
if [[ "$(env_get BW_ORGANIZATION_ID)" != "$org_id" ]]; then
  env_set BW_ORGANIZATION_ID "$org_id"
  echo "    Saved the organization ID to .env"
fi

list_keys() { bws-kit keys -p "$project_id"; }
existing=$(list_keys)
has() { grep -qxF "$1" <<<"$existing"; }
put() { # key value note; never overwrites (bws-kit ensure)
  SETUP_VALUE="$2" bws-kit ensure "$1" --value-env SETUP_VALUE -p "$project_id" --note "$3" >/dev/null
  echo "    Stored $1"
}

# --- Your addresses and MACs (home.yml, git-ignored) -------------------------
# Restored from Bitwarden (home/settings) when missing, or rebuilt once from
# the repo's history (they used to be in git). Then Bitwarden's copy is kept
# in line with the file, so a rebuild gets it back.
home_file="$repo/ansible/inventory/group_vars/all/home.yml"
if [[ ! -f "$home_file" ]]; then
  if has home/settings; then
    bws-kit get home/settings -p "$project_id" >"$home_file"
    step "Restored home.yml (addresses, MACs) from Bitwarden"
  elif python3 -I "$repo/scripts/lib/home-from-history.py" "$repo" >"$home_file.tmp" 2>/dev/null; then
    mv "$home_file.tmp" "$home_file"
    step "Rebuilt home.yml (addresses, MACs) from the repo's history"
  else
    rm -f "$home_file.tmp"
    cp "$home_file.example" "$home_file"
    step "home.yml started from the example"
    echo "    Put your gateway, trusted network and the guests' MACs in"
    echo "    ansible/inventory/group_vars/all/home.yml (scripts/hosts.sh lists the MACs)."
  fi
fi
if [[ "$(bws-kit get home/settings -p "$project_id" 2>/dev/null || true)" != "$(cat "$home_file")" ]]; then
  bws-kit put home/settings --stdin -p "$project_id" <"$home_file" >/dev/null
  step "Saved home.yml to Bitwarden (home/settings)"
fi

# --- 3. State passphrase ---------------------------------------------------
if has tofu/state-passphrase; then
  step "tofu/state-passphrase exists"
else
  step "Generating tofu/state-passphrase"
  bws-kit ensure tofu/state-passphrase --generate strong -p "$project_id" \
    --note "Encrypts OpenTofu state and plans. Losing it makes the state unreadable." >/dev/null
fi

# --- SSH key login to the node ---------------------------------------------
# Makes `ssh -o BatchMode=yes $PVE_SSH` work: uses your existing key (or makes
# ~/.ssh/id_ed25519), then copies it to root on the node with ssh-copy-id,
# which asks for the node's root password once. Safe to re-run.
ssh_ok() { ssh -o BatchMode=yes -o ConnectTimeout=10 "$PVE_SSH" true 2>/dev/null; }
ensure_ssh() {
  ssh_ok && return 0
  step "SSH key login to $PVE_SSH"
  if ! ask_can_prompt; then
    echo "    Not set up yet, and that needs the node's root password typed once."
    echo "    Run this script in a terminal (or scripts/needs-you.sh scripts/setup-bitwarden.sh)."
    return 1
  fi
  local key=""
  for k in "$HOME/.ssh/id_ed25519" "$HOME/.ssh/id_ecdsa" "$HOME/.ssh/id_rsa"; do
    [[ -f "$k.pub" ]] && { key=$k; break; }
  done
  if [[ -z "$key" ]]; then
    key="$HOME/.ssh/id_ed25519"
    echo "    No SSH key yet; creating $key (Enter twice for no passphrase, or choose one)."
    mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
    ssh-keygen -t ed25519 -f "$key" -C "$(whoami)@$(hostname -s) proxmox-infra" </dev/tty # ask-guarded
  fi
  ask_yn "Copy $key.pub to $PVE_SSH? You'll be asked for the node's root password once." Y || return 1
  if command -v ssh-copy-id >/dev/null; then
    ssh-copy-id -i "$key.pub" -o ConnectTimeout=10 "$PVE_SSH" </dev/tty || return 1 # ask-guarded
  else
    # authorized_keys on Proxmox is a symlink into /etc/pve; appending is fine.
    ssh -o ConnectTimeout=10 "$PVE_SSH" \
      'mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys' <"$key.pub" || return 1
  fi
  ssh-add "$key" 2>/dev/null || true # for tofu's SSH agent login
  ssh_ok || { echo "    Key login still fails after copying the key." >&2; return 1; }
  echo "    Key login works."
  # The Ansible baseline makes root's keys match github.com/<user>.keys, and
  # refuses to run if that would lock you out. Keep this key on GitHub.
  local gh_user keys
  gh_user=$(sed -n 's/^github_ssh_keys_user: *//p' "$repo/ansible/inventory/group_vars/proxmox/ssh.yml")
  if [[ -n "$gh_user" ]] && keys=$(curl -fsS --connect-timeout 5 "https://github.com/$gh_user.keys"); then
    if ! grep -qF "$(awk '{print $2}' "$key.pub")" <<<"$keys"; then
      echo "    Note: this key isn't on GitHub ($gh_user). Add it at https://github.com/settings/ssh/new"
      echo "    before running the Ansible host baseline:"
      echo "      $(cat "$key.pub")"
    fi
  fi
}

# --- 4. Proxmox API token (read-only) --------------------------------------
if has proxmox/api-token; then
  step "proxmox/api-token exists"
else
  step "Proxmox API token (read-only, PVEAuditor)"
  pve_token=""
  if [[ -n "${PVE_SSH:-}" ]] && ensure_ssh; then
    echo "    Creating tofu@pve!automation on $PVE_SSH"
    # Idempotent user/ACL; the token itself can only be created once.
    pve_token=$(ssh -o BatchMode=yes -o ConnectTimeout=10 "$PVE_SSH" bash -s <<'REMOTE'
set -e
pveum user list --output-format json | grep -q '"userid":"tofu@pve"' \
  || pveum user add tofu@pve --comment "OpenTofu (proxmox-infra)" >/dev/null
# A privilege-separated token gets the intersection of its own ACL and its
# user's, so the user needs the role too.
pveum acl modify / --users tofu@pve --roles PVEAuditor
if pveum user token list tofu@pve --output-format json | grep -q '"tokenid":"automation"'; then
  pveum acl modify / --tokens 'tofu@pve!automation' --roles PVEAuditor
  echo "EXISTS"; exit 0
fi
value=$(pveum user token add tofu@pve automation --privsep 1 --output-format json \
  | sed -n 's/.*"value":"\([^"]*\)".*/\1/p')
pveum acl modify / --tokens 'tofu@pve!automation' --roles PVEAuditor
echo "tofu@pve!automation=$value"
REMOTE
    ) || {
      echo "    Creating the token over SSH failed. Paste the token instead."
      pve_token=""
    }
    if [[ "$pve_token" == EXISTS ]]; then
      echo "    The token already exists on the node, and Proxmox only shows its value once."
      echo "    Paste it below, or delete it on the node (pveum user token remove tofu@pve automation) and re-run."
      pve_token=""
    fi
  else
    echo "    No SSH login to the node, so create the token there yourself:"
    echo "      pveum user add tofu@pve"
    echo "      pveum user token add tofu@pve automation --privsep 1"
    echo "      pveum acl modify / --users tofu@pve --roles PVEAuditor"
    echo "      pveum acl modify / --tokens 'tofu@pve!automation' --roles PVEAuditor"
  fi
  if [[ -z "$pve_token" ]]; then
    pve_token=$(ask_secret "Paste it as tofu@pve!automation=<uuid> (Enter to skip)" proxmox/api-token)
  fi
  if [[ -n "$pve_token" ]]; then
    [[ "$pve_token" == *'!'*=* ]] || die "expected user@realm!tokenid=uuid"
    put proxmox/api-token "$pve_token" "Proxmox API token for OpenTofu (bpg provider)."
  else
    echo "    Skipped. Re-run this script to add it."
  fi
fi
unset pve_token

# --- Node name (tofu's node_name must match Proxmox's, e.g. "dangerface") ---
if has proxmox/api-token && [[ -n "$(env_get PROXMOX_VE_ENDPOINT)" ]]; then
  api_token=$(bws-kit get proxmox/api-token -p "$project_id")
  insecure=()
  [[ "$(env_get PROXMOX_VE_INSECURE)" == true ]] && insecure=(-k)
  nodes=$(curl -fsS --connect-timeout 5 ${insecure[@]+"${insecure[@]}"} \
    -H "Authorization: PVEAPIToken=$api_token" \
    "$(env_get PROXMOX_VE_ENDPOINT | sed 's#/*$##')/api2/json/nodes" 2>/dev/null \
    | jq -r '.data[].node' 2>/dev/null || true)
  if [[ -n "$nodes" && "$(wc -l <<<"$nodes" | tr -d ' ')" == 1 ]]; then
    if [[ "$(env_get TF_VAR_node_name)" != "$nodes" ]]; then
      env_set TF_VAR_node_name "$nodes"
      step "Node name is $nodes (saved to .env as TF_VAR_node_name)"
    fi
  elif [[ -n "$nodes" ]]; then
    echo "    More than one node ($(tr '\n' ' ' <<<"$nodes")). Set TF_VAR_node_name in .env."
  fi
  unset api_token
fi

# --- 5. Tailscale ----------------------------------------------------------
ts() { # key prompt note
  if has "$1"; then
    step "$1 exists"
    return
  fi
  step "$1"
  local v
  v=$(ask_secret "$2 (Enter to skip)" "$1")
  if [[ -n "$v" ]]; then put "$1" "$v" "$3"; else echo "    Skipped. Re-run this script to add it."; fi
}
# Settings > Trust credentials > OAuth, Write on policy file, DNS and auth keys
# (tag:homelab). See docs/TAILSCALE.md.
# A credential can't gain scopes later, so hardening the node (devices:core
# and feature_settings) needs a new one: --replace-tailscale-oauth stores it.
if ((replace_ts_oauth)); then
  step "Replacing the Tailscale OAuth credential"
  ask_can_prompt || ask_stop "a new Tailscale OAuth client ID and secret" \
    "Run scripts/needs-you.sh scripts/setup-bitwarden.sh --replace-tailscale-oauth"
  for k in tailscale/oauth-client-id tailscale/oauth-client-secret; do
    v=$(ask_secret "New $k" "$k")
    [[ -n "$v" ]] || die "no value for $k, nothing replaced"
    printf '%s' "$v" | bws-kit put "$k" --stdin -p "$project_id" >/dev/null
    echo "    Replaced $k"
  done
  unset v
  existing=$(list_keys)
  echo "    Delete the old credential in the admin console (Settings > Trust credentials)."
fi
ts tailscale/oauth-client-id "Tailscale OAuth client ID (Settings > Trust credentials, see docs/TAILSCALE.md)" \
  "Tailscale OAuth client (policy_file, dns, auth_keys) for tofu/tailscale.tf."
ts tailscale/oauth-client-secret "Tailscale OAuth client secret" \
  "Tailscale OAuth client (policy_file, dns, auth_keys) for tofu/tailscale.tf."
# tailscale/auth-key is created by tofu (tofu/tailscale.tf).

# Home Assistant's backup encryption key (its "emergency kit"), needed to
# restore a backup from Google Drive (docs/HAOS.md). Only once HA exists.
ts haos/backup-encryption-key "Home Assistant backup encryption key (Settings > System > Backups; see docs/HAOS.md)" \
  "Encrypts Home Assistant's backups (Google Drive). Needed to restore one (docs/HAOS.md)."

# Optional, for ansible/playbooks/haos.yml (docs/HAOS.md). Without a location
# Home Assistant guesses it from your public IP.
ts haos/home-location "Home Assistant map position as lat,long (e.g. 34.05,-118.24)" \
  "Home Assistant's home location (lat,long[,elevation]), set by playbooks/haos.yml."
# Only needed if Home Assistant's owner was created by hand with another
# username or password: profile > Security > Long-lived access tokens.
ts haos/api-token "Home Assistant long-lived access token (only if you onboarded by hand)" \
  "Lets playbooks/haos.yml manage Home Assistant when the owner wasn't made by it."

# Your personal API key, for scripts/vault-logins.sh (browser logins in your
# own vault). Web vault: Settings > Security > Keys > View API key.
ts bitwarden/vault-client-id "Your Bitwarden personal API key client_id (Settings > Security > Keys > View API key)" \
  "Personal API key (Password Manager) for scripts/vault-logins.sh."
ts bitwarden/vault-client-secret "Its client_secret" \
  "Personal API key (Password Manager) for scripts/vault-logins.sh."

# machine-setup's images are private on GHCR. playbooks/fedora.yml uses this
# to switch the Fedora CoreOS VM to its image (and it stays on the VM for
# updates). Only asked while the VM is turned on.
if [[ "$(env_get TF_VAR_fedora_enabled)" == true ]]; then
  ts machine-setup/ghcr-token "GitHub token with only read:packages, for machine-setup's image (github.com/settings/tokens/new?scopes=read:packages)" \
    "Pulls ghcr.io/philng/machine-setup-coreos for the Fedora CoreOS VM (playbooks/fedora.yml)."
fi

# Tandoor's nutrition lookups (playbooks/tandoor-nutrition.yml). Free, by
# email, in about a minute: https://fdc.nal.usda.gov/api-key-signup
ts tandoor/fdc-api-key "USDA FoodData Central API key for Tandoor (https://fdc.nal.usda.gov/api-key-signup, see docs/TANDOOR.md)" \
  "Tandoor Recipes' key for USDA FoodData Central nutrition lookups (docs/TANDOOR.md)."

# speediance-mcp's sign-in on the workout container (playbooks/workout.yml,
# docs/WORKOUT.md). Your own Speediance account, the one the phone app uses.
ts speediance/email "Speediance account email (for speediance-mcp, see docs/WORKOUT.md)" \
  "Speediance sign-in for speediance-mcp on the workout container (docs/WORKOUT.md)."
ts speediance/password "Speediance account password" \
  "Speediance sign-in for speediance-mcp on the workout container (docs/WORKOUT.md)."

# The bw CLI's old login folder from before bws-kit (vault-sync keeps its
# own in ~/.config/proxmox-infra/bw-cli). Nothing reads it any more.
if [[ -d "$repo/.bw-cli" ]]; then
  rm -rf -- "$repo/.bw-cli"
  step "Removed the unused .bw-cli/ folder"
fi

# --- One machine account for this repo and unifi-infra ------------------------
# Only on a computer where unifi-infra is set up (its bws-kit login is saved).
if [[ -n "$(env -u BWS_ACCESS_TOKEN -u BWS_KIT_ENV_FILE BWS_KIT_SERVICE=unifi-infra bws-kit creds get BWS_ACCESS_TOKEN)" ]]; then
  "$repo/scripts/share-bitwarden-token.sh"
fi

# --- Logins and recovery keys in your vault ---------------------------------
# Only offered when what's in Secrets Manager changed since the last copy on
# this computer (bws-kit vault-sync --is-current reads no vault).
existing=$(list_keys)
if has bitwarden/vault-client-id && has bitwarden/vault-client-secret \
  && ! "$repo/scripts/vault-logins.sh" --is-current >/dev/null 2>&1; then
  step "Your vault"
  if ! ask_can_prompt; then
    echo "    They changed. Run scripts/vault-logins.sh in a terminal to copy them (it asks for your master password)."
  elif ask_yn "Copy the browser logins and recovery keys into your vault now? Asks for your master password." N; then
    "$repo/scripts/vault-logins.sh" </dev/tty || echo "    That didn't finish; run scripts/vault-logins.sh again later." # ask-guarded
  fi
fi

# --- Summary ---------------------------------------------------------------
missing=()
for k in tofu/state-passphrase proxmox/api-token tailscale/oauth-client-id tailscale/oauth-client-secret; do
  has "$k" || missing+=("$k")
done
echo
if ((${#missing[@]})); then
  echo "Still missing (tofu needs these): ${missing[*]}. Re-run this script to add them."
else
  echo "Bitwarden is ready. Next: scripts/doctor.sh checks everything else."
fi
unset token BWS_ACCESS_TOKEN
