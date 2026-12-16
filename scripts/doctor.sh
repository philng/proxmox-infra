#!/usr/bin/env bash
# Read-only preflight: checks everything this repo needs and prints one
# pass/fail list with the fix for each failure. Changes nothing anywhere.
#
#   scripts/doctor.sh           # everything
#   scripts/doctor.sh --tofu    # only what tofu needs (adopt-guests.sh and
#                               # apply.sh run this first)
#   scripts/doctor.sh --tools   # only the tools (CI runs this after a
#                               # fresh scripts/bootstrap.sh)
#   scripts/doctor.sh --quiet   # print only problems
#
# Exits 1 if anything FAILs. WARN lines are worth fixing but don't block.
set -uo pipefail

only_tofu=0
only_tools=0
quiet=0
for arg in "$@"; do
  case $arg in
    --tofu) only_tofu=1 ;;
    --tools) only_tools=1 ;;
    --quiet) quiet=1 ;;
    -h | --help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo" || exit 1
export PATH="$PATH:$HOME/.local/bin" BWS_KIT_SERVICE=proxmox-infra BWS_KIT_ENV_FILE="$repo/.env"

fails=0
warns=0
if [[ -t 1 ]]; then g=$'\e[32m' r=$'\e[31m' y=$'\e[33m' n=$'\e[0m'; else g="" r="" y="" n=""; fi
ok() { ((quiet)) || printf '  %sok%s    %s\n' "$g" "$n" "$1"; }
fail() { # $1 = what, $2 = fix
  printf '  %sFAIL%s  %s\n' "$r" "$n" "$1"
  [[ -n "${2:-}" ]] && printf '        fix: %s\n' "$2"
  fails=$((fails + 1))
}
warn() {
  printf '  %sWARN%s  %s\n' "$y" "$n" "$1"
  [[ -n "${2:-}" ]] && printf '        fix: %s\n' "$2"
  warns=$((warns + 1))
}
section() { ((quiet)) || printf '\n%s\n' "$1"; }
placeholder() { [[ -z "$1" || "$1" == *tail0000* || "$1" == *00000000-0000* || "$1" == *xxxxxxxx* ]]; }

# --- Tools -----------------------------------------------------------------
section "Tools"
for t in tofu jq bws-kit bws bw drive-backup rclone curl ssh python3; do
  if command -v "$t" >/dev/null; then ok "$t"; else fail "$t not found" "scripts/bootstrap.sh (then open a new terminal)"; fi
done
if command -v tofu >/dev/null; then
  v=$(tofu version 2>/dev/null | sed -n 's/^OpenTofu v\([0-9.]*\).*/\1/p' | head -1)
  major=${v%%.*} rest=${v#*.} minor=${rest%%.*}
  if [[ -n "$v" ]] && ((major > 1 || (major == 1 && minor >= 8))); then
    ok "OpenTofu $v (needs 1.8+ for state encryption)"
  else
    fail "OpenTofu ${v:-unknown}: needs 1.8 or newer" "scripts/bootstrap.sh installs the pinned version"
  fi
fi
if ((!only_tofu)); then
  if command -v ansible-playbook >/dev/null; then ok "ansible-playbook"; else fail "ansible-playbook not found" "scripts/bootstrap.sh (it goes into .venv)"; fi
fi
if ((only_tools)); then
  for t in ansible-galaxy pre-commit; do
    if command -v "$t" >/dev/null; then ok "$t"; else fail "$t not found" "scripts/bootstrap.sh (it goes into .venv)"; fi
  done
  if [[ -d .ansible/collections/ansible_collections/community/proxmox && -d .ansible/collections/ansible_collections/bitwarden/secrets ]]; then
    ok "Ansible collections (community.proxmox, bitwarden.secrets)"
  else
    fail "Ansible collections missing from .ansible/collections" "scripts/bootstrap.sh (mise run setup)"
  fi
  echo
  if ((fails)); then echo "${r}$fails tool check(s) failed${n}"; exit 1; fi
  echo "${g}All tools found${n}"
  exit 0
fi

# --- .env and secrets ------------------------------------------------------
section ".env and Bitwarden"
if [[ ! -f .env ]]; then
  fail ".env missing" "scripts/setup-bitwarden.sh"
  echo
  echo "Stopping: everything else needs .env."
  exit 1
fi
perm=$(stat -c '%a' .env 2>/dev/null || stat -f '%Lp' .env 2>/dev/null)
if [[ "$perm" == 600 ]]; then ok ".env is private (600)"; else warn ".env mode is $perm" "chmod 600 .env"; fi

# Read .env in a subshell-safe way (it only holds KEY="value" lines).
set -a
# shellcheck disable=SC1091
source .env
set +a
for k in BWS_ACCESS_TOKEN BW_ORGANIZATION_ID PROXMOX_VE_ENDPOINT PVE_SSH TF_VAR_proxmox_ssh_address; do
  if placeholder "${!k:-}"; then fail "$k is not set in .env" "scripts/setup-bitwarden.sh"; else ok "$k is set"; fi
done

loaded=0
if out=$(
  # shellcheck disable=SC1091
  source scripts/load-secrets.sh 2>&1 && env | grep -E '^(BW_API_URL|BW_IDENTITY_API_URL|TF_VAR_state_passphrase)='
); then
  loaded=1
  ok "load-secrets.sh works (state passphrase found)"
  grep -q '^BW_API_URL=https://' <<<"$out" && ok "Bitwarden API URL: $(sed -n 's/^BW_API_URL=//p' <<<"$out")"
  grep -q '^BW_IDENTITY_API_URL=https://' <<<"$out" && ok "Bitwarden identity URL: $(sed -n 's/^BW_IDENTITY_API_URL=//p' <<<"$out")"
else
  fail "load-secrets.sh failed: $(tail -1 <<<"$out")" "scripts/setup-bitwarden.sh"
fi

secrets_json=""
if ((loaded)); then
  # shellcheck disable=SC1091
  source scripts/load-secrets.sh >/dev/null 2>&1
  if projects=$(bws project list --output json 2>/dev/null); then
    if jq -e '[.[] | select(.name == "proxmox-infra")] | length == 1' <<<"$projects" >/dev/null; then
      ok "Bitwarden project proxmox-infra is visible"
    else
      fail "Bitwarden project proxmox-infra not found (or seen twice)" "scripts/setup-bitwarden.sh creates it; check the machine account has access"
    fi
  else
    fail "bws can't list projects" "check BWS_ACCESS_TOKEN, and --eu if your account is on bitwarden.eu"
  fi
  secrets_json=$(bws secret list --output json 2>/dev/null || echo '[]')
  for k in proxmox/api-token tofu/state-passphrase; do
    if jq -e --arg k "$k" 'any(.[]; .key == $k)' <<<"$secrets_json" >/dev/null; then ok "secret $k"; else fail "secret $k missing" "scripts/setup-bitwarden.sh"; fi
  done
  dupes=$(jq -r 'group_by(.key)[] | select(length > 1) | .[0].key' <<<"$secrets_json")
  [[ -z "$dupes" ]] || warn "duplicate secret names in Bitwarden: $(tr '\n' ' ' <<<"$dupes")" "delete the extra copies in Secrets Manager (tofu uses the first)"
fi
secret() { jq -r --arg k "$1" '[.[] | select(.key == $k)][0].value // empty' <<<"${secrets_json:-[]}"; }

# --- Proxmox API -----------------------------------------------------------
section "Proxmox API"
endpoint=${PROXMOX_VE_ENDPOINT%/}
curl_k=()
[[ "${PROXMOX_VE_INSECURE:-false}" == true ]] && curl_k=(-k)
api_token=$(secret proxmox/api-token)
api() { curl -fsS --connect-timeout 5 ${curl_k[@]+"${curl_k[@]}"} -H "Authorization: PVEAPIToken=$api_token" "$endpoint/api2/json/$1"; }

reachable=0
code=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 ${curl_k[@]+"${curl_k[@]}"} "$endpoint/api2/json/version" || true)
if [[ "$code" =~ ^(200|401)$ ]]; then
  reachable=1
  ok "API reachable at $endpoint"
elif [[ "$code" == 000 && ${#curl_k[@]} == 0 ]] && curl -ks -o /dev/null --connect-timeout 5 "$endpoint/api2/json/version"; then
  fail "API at $endpoint has a self-signed certificate" "re-run scripts/setup-bitwarden.sh (it detects the certificate and sets PROXMOX_VE_INSECURE)"
else
  fail "can't reach the API at $endpoint (HTTP $code)" "check the address (scripts/setup-bitwarden.sh --node <LAN IP>) and that you're on that network"
fi

if [[ -n "$api_token" ]] && ((reachable)); then
  if ver=$(api version 2>/dev/null | jq -r '.data.version'); then
    ok "API token works (Proxmox VE $ver)"
    nodes=$(api nodes 2>/dev/null | jq -r '.data[].node')
    want=${TF_VAR_node_name:-pve}
    if grep -qxF "$want" <<<"$nodes"; then
      ok "node_name \"$want\" exists"
    else
      fail "node_name is \"$want\" but the node is called: $(tr '\n' ' ' <<<"$nodes")" "add TF_VAR_node_name=\"$(head -1 <<<"$nodes")\" to .env (or re-run scripts/setup-bitwarden.sh)"
    fi
    perms=$(api 'access/permissions?path=/' 2>/dev/null | jq -c '.data["/"] // {}')
    if jq -e '.["VM.Audit"] == 1' <<<"$perms" >/dev/null; then
      if jq -e '.["VM.Allocate"] == 1' <<<"$perms" >/dev/null; then
        ok "token role: can manage guests (TofuGuests)"
      else
        ok "token role: read-only (enough to import; scripts/token-role.sh guests to manage)"
      fi
      jq -e '.["Datastore.Allocate"] == 1 or .["Sys.Modify"] == 1 or .["Permissions.Modify"] == 1' <<<"$perms" >/dev/null \
        && warn "the token has storage-admin or permission rights it doesn't need" "scripts/token-role.sh guests (or readonly)"
    else
      fail "the token can't see guests (no VM.Audit on /)" "scripts/token-role.sh readonly (sets the role on both tofu@pve and the token)"
    fi
    count=$(api 'cluster/resources?type=vm' 2>/dev/null | jq '.data | length')
    if [[ "${count:-0}" -gt 0 ]]; then
      ok "token sees $count guest(s): $(api 'cluster/resources?type=vm' | jq -r '[.data[] | "\(.vmid) \(.name)"] | join(", ")')"
    else
      fail "token sees no guests" "scripts/token-role.sh readonly"
    fi
  else
    fail "the API rejects the token in Bitwarden (proxmox/api-token)" "it should look like tofu@pve!automation=<uuid>; re-create it (docs/BITWARDEN.md)"
  fi
fi

# --- SSH to the node -------------------------------------------------------
section "SSH to the node"
if placeholder "${PVE_SSH:-}"; then
  fail "PVE_SSH not set" "scripts/setup-bitwarden.sh"
elif ssh -o BatchMode=yes -o ConnectTimeout=5 "$PVE_SSH" true 2>/dev/null; then
  ok "key login to $PVE_SSH"
else
  fail "no key login to $PVE_SSH" "scripts/setup-bitwarden.sh (sets up your key with ssh-copy-id)"
fi
if ssh-add -l >/dev/null 2>&1; then
  ok "ssh-agent has a key (tofu's SSH steps use the agent)"
else
  warn "ssh-agent has no keys loaded" "ssh-add ~/.ssh/id_ed25519 (macOS: ssh-add --apple-use-keychain ...)"
fi

# --- OpenTofu --------------------------------------------------------------
section "OpenTofu"
if [[ -d tofu/.terraform/providers ]]; then ok "tofu is initialized"; else warn "tofu not initialized yet" "nothing to do: the scripts run scripts/tofu-init.sh themselves"; fi
if [[ -f tofu/.terraform.lock.hcl ]]; then
  if git ls-files --error-unmatch tofu/.terraform.lock.hcl >/dev/null 2>&1; then
    ok "lock file is committed"
  else
    warn "tofu/.terraform.lock.hcl isn't committed" "git add tofu/.terraform.lock.hcl && git commit -m 'Add tofu lock file'"
  fi
fi
[[ -f tofu/imports.tf ]] && warn "tofu/imports.tf is left over from an unfinished adopt" "re-run scripts/adopt-guests.sh, or delete tofu/imports.tf"

# --- Tailscale (optional) --------------------------------------------------
section "Tailscale"
ts_id=$(secret tailscale/oauth-client-id)
ts_secret=$(secret tailscale/oauth-client-secret)
if [[ -z "$ts_id" || -z "$ts_secret" ]]; then
  warn "no Tailscale OAuth credential in Bitwarden: tofu leaves Tailscale alone" "optional; see docs/TAILSCALE.md"
else
  code=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 \
    --data-urlencode "client_id=$ts_id" --data-urlencode "client_secret=$ts_secret" \
    https://api.tailscale.com/api/v2/oauth/token || true)
  if [[ "$code" == 200 ]]; then ok "Tailscale OAuth credential works"; else fail "Tailscale rejects the OAuth credential (HTTP $code)" "re-create it (docs/TAILSCALE.md) and update both secrets"; fi
  if [[ "${TF_VAR_tailscale_owner:-}" == *@* ]]; then
    ok "tailnet policy owner: $TF_VAR_tailscale_owner (must match admin console > Users exactly)"
  else
    fail "TF_VAR_tailscale_owner isn't set" "scripts/setup-bitwarden.sh (reads it from the Tailscale app and saves it to .env); the policy only lets that login in"
  fi
fi
unset ts_id ts_secret api_token

# --- Ansible ---------------------------------------------------------------
if ((!only_tofu)); then
  section "Ansible"
  inv=ansible/inventory/hosts.yml
  if [[ ! -f "$inv" ]]; then
    fail "$inv missing" "cp ansible/inventory/hosts.yml.example $inv (setup-bitwarden.sh does this)"
  elif command -v ansible >/dev/null; then
    # Go over the LAN unless the node address in .env is a Tailscale name.
    via_lan=1
    [[ "${PVE_SSH:-}" == *.ts.net ]] && via_lan=0
    if (cd ansible && VIA_LAN=$via_lan ansible-inventory --list >/dev/null 2>&1); then ok "inventory parses"; else fail "inventory doesn't parse" "cd ansible && ansible-inventory --list"; fi
    if (cd ansible && VIA_LAN=$via_lan ansible proxmox -m ansible.builtin.ping -o >/dev/null 2>&1); then
      ok "Ansible reaches the node"
    else
      fail "Ansible can't reach the node" "cd ansible && VIA_LAN=$via_lan ansible proxmox -m ping -vvv"
    fi
    # LXCs are reached with `pct exec <id> -- <command>`, which runs a program,
    # not a shell, so check with a real executable (not the `command` builtin).
    for h in fileserver adguard tandoor workout; do
      if (cd ansible && VIA_LAN=$via_lan ansible "$h" -m ansible.builtin.raw -a '/usr/bin/python3 --version' -o >/dev/null 2>&1); then
        ok "Ansible reaches $h (python3 present)"
      else
        fail "Ansible can't reach $h, or it has no python3" "cd ansible && VIA_LAN=$via_lan ansible $h -m raw -a '/usr/bin/python3 --version' -vvv; inside: apt install python3"
      fi
    done
    ids=ansible/inventory/group_vars/all/bitwarden_ids.yml
    if [[ ! -f "$ids" ]]; then
      warn "bitwarden_ids.yml not generated yet (users.yml, app-config.yml and rotate-credentials.yml need it)" "scripts/apply.sh once (tofu writes it)"
    elif ! grep -qE '^  "?admin_user"?:' "$ids"; then
      warn "bitwarden_ids.yml has no admin_user password yet (users.yml needs it)" "scripts/apply.sh (makes user/<name>/password)"
    else
      ok "bitwarden_ids.yml has the secret IDs"
    fi
  fi
fi

echo
if ((fails)); then
  echo "${r}$fails check(s) failed${n}, $warns warning(s). Fix the FAIL lines above and run scripts/doctor.sh again."
  exit 1
fi
((quiet)) && ((warns == 0)) && exit 0
echo "${g}All checks passed${n} ($warns warning(s))."
