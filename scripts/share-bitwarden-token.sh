#!/usr/bin/env bash
# One Bitwarden machine account for this repo and unifi-infra
# (docs/BITWARDEN.md, "One machine account for both repos"). Safe to re-run:
# it checks first and changes only what differs.
#
#   scripts/share-bitwarden-token.sh          # check, then switch (asks first)
#   scripts/share-bitwarden-token.sh --check  # only report; changes nothing
#
# The shared account is the `homelab-infra` machine account (the token in .env;
# called `proxmox-infra` before it was shared: renaming keeps its tokens). The projects stay apart; the account gets "Can read,
# write" on unifi-infra and drive-backup too. The Claude admin VM's window
# token (`proxmox-infra-claude`) stays on proxmox-infra alone.
#
#   1. Checks that this repo's token sees the unifi-infra and drive-backup
#      projects. If not, it prints the one step in the Bitwarden web app
#      (there's no API for project access) and stops.
#   2. For each other bws-kit login on this computer, it compares the saved
#      token with this repo's: unifi-infra's (the Keychain entry bin/bws-creds
#      and bws-kit share) and your own default one (drive-backup-setup.sh and
#      backup-state.sh use it). One that differs is replaced, after a yes,
#      and checked against its project. A login that isn't saved here is
#      left alone.
#   3. Once nothing on this computer uses another token, it says the old
#      unifi-infra machine account can be deleted (by hand: no API either).
set -euo pipefail

check=0
case ${1:-} in
  "") ;;
  --check) check=1 ;;
  -h | --help) sed -n '2,/^set -e/{/^#/p;}' "$0"; exit 0 ;;
  *) echo "unknown option: $1" >&2; exit 2 ;;
esac

repo="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck disable=SC1091 # scripts/lib/ask.sh
. "$repo/scripts/lib/ask.sh"
export PATH="$PATH:$HOME/.local/bin"
for cmd in bws-kit bws jq; do
  command -v "$cmd" >/dev/null || { echo "$cmd not found. Run scripts/bootstrap.sh first." >&2; exit 1; }
done
step() { printf '\n==> %s\n' "$*"; }

# A bws-kit login's saved value, read only from its own store (Keychain,
# Secret Service or its file), never from this shell's environment.
cred() { # service name
  env -u BWS_ACCESS_TOKEN -u BWS_PROJECT_ID -u BWS_SERVER_URL -u BWS_KIT_ENV_FILE \
    BWS_KIT_SERVICE="$1" bws-kit creds get "$2"
}
cred_set() { # service name value
  env -u BWS_ACCESS_TOKEN -u BWS_PROJECT_ID -u BWS_SERVER_URL -u BWS_KIT_ENV_FILE \
    BWS_KIT_SERVICE="$1" bws-kit creds set "$2" "$3"
}
# Names of the projects a token can see, one per line ('' if it's refused).
projects_of() { # token
  BWS_ACCESS_TOKEN="$1" bws project list --output json 2>/dev/null | jq -r '.[].name' || true
}

# --- 1. This repo's token and what it can see --------------------------------
token=$(env -u BWS_ACCESS_TOKEN -u BWS_PROJECT_ID -u BWS_SERVER_URL \
  BWS_KIT_SERVICE=proxmox-infra BWS_KIT_ENV_FILE="$repo/.env" bws-kit creds get BWS_ACCESS_TOKEN)
server=$(env -u BWS_ACCESS_TOKEN -u BWS_PROJECT_ID -u BWS_SERVER_URL \
  BWS_KIT_SERVICE=proxmox-infra BWS_KIT_ENV_FILE="$repo/.env" bws-kit creds get BWS_SERVER_URL)
[[ -n "$token" ]] || { echo "No access token in .env yet: run scripts/setup-bitwarden.sh first." >&2; exit 1; }
if [[ -n "$server" ]]; then export BWS_SERVER_URL="$server"; else unset BWS_SERVER_URL; fi

step "The homelab-infra machine account's projects"
seen=$(projects_of "$token")
[[ -n "$seen" ]] || { echo "Bitwarden refused the token in .env: run scripts/setup-bitwarden.sh." >&2; exit 1; }
missing=()
for p in proxmox-infra unifi-infra drive-backup; do
  if grep -qxF "$p" <<<"$seen"; then echo "    $p: yes"; else echo "    $p: no access"; missing+=("$p"); fi
done
if ((${#missing[@]})); then
  echo
  echo "    In the Bitwarden web app (Secrets Manager), for each of: ${missing[*]}"
  echo "    Projects > (project) > Machine accounts > add \"homelab-infra\" with"
  echo "    \"Can read, write\". Then run this again. (Bitwarden has no API for this.)"
  exit 0
fi

# --- 2. The other logins on this computer --------------------------------------
# service, the project its token must reach, what uses it
logins=(
  "unifi-infra|unifi-infra|the unifi-infra repo (bin/bws-creds, bws-kit)"
  "bws-kit|drive-backup|your own bws-kit login (drive-backup-setup.sh, backup-state.sh)"
)
pending=0
for l in "${logins[@]}"; do
  IFS='|' read -r svc need what <<<"$l"
  step "$what"
  have=$(cred "$svc" BWS_ACCESS_TOKEN)
  if [[ -z "$have" ]]; then
    echo "    Not set up on this computer; nothing to change."
    continue
  fi
  if [[ "$have" == "$token" ]]; then
    echo "    Already uses the shared token."
    continue
  fi
  echo "    Uses another machine account's token."
  if ((check)); then
    echo "    Would switch it to the shared token (run without --check)."
    pending=1
    continue
  fi
  if ! ask_yn "Switch $svc's saved token to the shared homelab-infra one?" N; then
    echo "    Left as it is."
    pending=1
    continue
  fi
  cred_set "$svc" BWS_ACCESS_TOKEN "$token"
  [[ -n "$server" && "$(cred "$svc" BWS_SERVER_URL)" != "$server" ]] && cred_set "$svc" BWS_SERVER_URL "$server"
  # Its own project, by the ID it saved (unifi-infra keeps BWS_PROJECT_ID).
  pid=$(cred "$svc" BWS_PROJECT_ID)
  if [[ -n "$pid" ]]; then
    BWS_ACCESS_TOKEN="$token" bws secret list "$pid" >/dev/null 2>&1 \
      || { echo "    Switched, but the shared token can't read its project ($need). Check its access, then run this again." >&2; exit 1; }
  fi
  echo "    Switched; Bitwarden accepts it for $need."
done

# --- 3. The old account ----------------------------------------------------------
# The Claude admin VM's drive-backup token (handed out in a window) must not
# be the old account's either, or deleting it breaks backup-state.sh there.
pid=$(env -u BWS_ACCESS_TOKEN -u BWS_PROJECT_ID -u BWS_SERVER_URL \
  BWS_KIT_SERVICE=proxmox-infra BWS_KIT_ENV_FILE="$repo/.env" bws-kit creds get BWS_PROJECT_ID)
window=$(BWS_ACCESS_TOKEN="$token" BWS_PROJECT_ID="$pid" bws-kit get claude/window-drive-backup-token 2>/dev/null || true)
if [[ -n "$window" && "$window" != "$token" ]] && grep -qxF unifi-infra <<<"$(projects_of "$window")"; then
  step "The Claude admin VM's drive-backup token"
  echo "    claude/window-drive-backup-token can see the unifi-infra project, so it's"
  echo "    probably the old unifi-infra account's. Replace it before deleting that account."
  pending=1
fi
unset window

echo
if ((pending)); then
  echo "Not everything on this computer uses the shared token yet. Keep the unifi-infra"
  echo "machine account until it does."
else
  echo "Everything on this computer uses the shared homelab-infra machine account."
  echo "Once unifi-infra's 'mise run plan' works, delete the old one in the web app:"
  echo "Secrets Manager > Machine accounts > unifi-infra > Delete (docs/BITWARDEN.md)."
fi
