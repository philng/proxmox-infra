#!/usr/bin/env bash
# Copies the browser logins in scripts/vault-logins.json from Secrets Manager
# into your own Bitwarden vault (Password Manager), as Login items with URL
# and username in one folder ("Homelab"), so the browser extension can
# autofill them. Secrets Manager stays the source of truth: re-run this after
# a password rotation. Safe to re-run: it only creates or updates what
# differs, and asks before deleting anything.
#
#   scripts/vault-logins.sh           # create/update the items
#   scripts/vault-logins.sh --check   # show what would change, change nothing
#
# Needs (once): your personal API key in Secrets Manager, stored by
# scripts/setup-bitwarden.sh (bitwarden/vault-client-id, -client-secret).
# Asks for your master password on every run to unlock the vault; Bitwarden
# has no way around that. Set BW_PASSWORD in your shell to skip the prompt.
#
# The bw CLI keeps its login in .bw-cli/ in this repo (git-ignored), apart
# from any bw login of your own, and is locked again when the script ends.
# Items it manages carry a "managed-by: proxmox-infra" field. One of those
# whose entry left vault-logins.json is offered for deletion (to the trash).
set -euo pipefail

check=0
while (($#)); do
  case $1 in
    --check) check=1 ;;
    -h | --help) sed -n '2,/^set -e/{/^#/p;}' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo"
config="$repo/scripts/vault-logins.json"
project_name="proxmox-infra"
marker="proxmox-infra"

die() { echo "ERROR: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }
for cmd in bw bws jq; do
  command -v "$cmd" >/dev/null || die "$cmd not found. Run scripts/bootstrap.sh first."
done
[[ -f .env ]] || die "no .env. Run scripts/bootstrap.sh first."
set -a
# shellcheck disable=SC1091
source "$repo/.env"
set +a
[[ -n "${BWS_ACCESS_TOKEN:-}" ]] || die "no BWS_ACCESS_TOKEN in .env. Run scripts/setup-bitwarden.sh."

# --- Placeholders: {admin_user}, {pve_lan} ----------------------------------
yaml_value() { # $1 = key, $2.. = files; first plain "key: value" found
  local f v
  for f in "${@:2}"; do
    [[ -f "$f" ]] || continue
    v=$(sed -nE "s/^[[:space:]]*$1:[[:space:]]*\"?([^\"#[:space:]]+)\"?.*/\1/p" "$f" | head -1)
    [[ -n "$v" ]] && { printf '%s' "$v"; return 0; }
  done
}
admin_user=$(yaml_value admin_user ansible/inventory/group_vars/all/users.yml)
pve_lan=$(yaml_value pve_lan ansible/inventory/hosts.yml ansible/inventory/hosts.yml.example)
[[ -n "$admin_user" ]] || die "admin_user not found in ansible/inventory/group_vars/all/users.yml"
[[ -n "$pve_lan" ]] || die "pve_lan not found in ansible/inventory/hosts.yml"

wanted=$(jq --arg u "$admin_user" --arg p "$pve_lan" '
  def fill: gsub("\\{admin_user\\}"; $u) | gsub("\\{pve_lan\\}"; $p);
  {folder: .folder,
   logins: [.logins[] | {name: (.name | fill), username: (.username | fill),
                         secret: (.secret | fill), uris: [.uris[] | fill],
                         notes: ((.notes // "") | fill)}]}' "$config") \
  || die "can't read $config"
folder_name=$(jq -r '.folder' <<<"$wanted")

# --- Secrets from Secrets Manager -------------------------------------------
step "Reading secrets from Secrets Manager"
project_id=$(bws project list --output json 2>/dev/null \
  | jq -r --arg n "$project_name" '[.[] | select(.name == $n)][0].id // empty') \
  || true
[[ -n "$project_id" ]] || die "can't see the $project_name project in Secrets Manager (scripts/doctor.sh)"
secrets=$(bws secret list --output json 2>/dev/null \
  | jq --arg p "$project_id" '[.[] | select(.projectId == $p) | {key, value}]') \
  || die "bws secret list failed (scripts/doctor.sh)"
sm() { jq -r --arg k "$1" '[.[] | select(.key == $k)][0].value // empty' <<<"$secrets"; }

missing=$(jq -r --argjson s "$secrets" '.logins[].secret as $k
  | select([$s[] | select(.key == $k)] | length == 0) | $k' <<<"$wanted")
if [[ -n "$missing" ]]; then
  echo "    Not in Secrets Manager yet, so skipped: $(tr '\n' ' ' <<<"$missing")"
  echo "    (tofu makes them: scripts/apply.sh; then re-run this script)"
fi

client_id=$(sm bitwarden/vault-client-id)
client_secret=$(sm bitwarden/vault-client-secret)
if [[ -z "$client_id" || -z "$client_secret" ]]; then
  die "your personal API key isn't in Secrets Manager yet. Run scripts/setup-bitwarden.sh
       and paste client_id and client_secret from the web vault:
       Settings > Security > Keys > View API key."
fi

# --- bw CLI: its own data folder, logged in with the API key ---------------
export BITWARDENCLI_APPDATA_DIR="$repo/.bw-cli"
mkdir -p "$BITWARDENCLI_APPDATA_DIR"
chmod 700 "$BITWARDENCLI_APPDATA_DIR"
export BW_NOINTERACTION=true
trap 'bw lock >/dev/null 2>&1 || true; unset BW_SESSION BW_CLIENTID BW_CLIENTSECRET' EXIT

case "${BWS_SERVER_URL:-}" in
  *bitwarden.eu*) want_server="https://vault.bitwarden.eu" ;;
  *) want_server="https://vault.bitwarden.com" ;;
esac
status=$(bw status 2>/dev/null) || die "bw status failed"
have_server=$(jq -r '.serverUrl // "https://vault.bitwarden.com"' <<<"$status")
[[ "$have_server" == "https://bitwarden.com" ]] && have_server="https://vault.bitwarden.com"
if [[ "$have_server" != "$want_server" ]]; then
  if [[ "$(jq -r .status <<<"$status")" != unauthenticated ]]; then
    bw logout >/dev/null 2>&1 || true
  fi
  bw config server "$want_server" >/dev/null
  status=$(bw status)
fi

if [[ "$(jq -r .status <<<"$status")" == unauthenticated ]]; then
  step "Logging in to your vault with your API key"
  BW_CLIENTID="$client_id" BW_CLIENTSECRET="$client_secret" bw login --apikey >/dev/null \
    || die "Bitwarden refused the API key. Get a fresh one (Settings > Security > Keys)
       and replace bitwarden/vault-client-id and -secret in Secrets Manager."
  status=$(bw status)
fi
unset client_id client_secret
echo "    Vault: $(jq -r .userEmail <<<"$status") on $want_server"

step "Unlocking your vault"
if [[ -z "${BW_PASSWORD:-}" ]]; then
  read -r -s -p "    Master password: " BW_PASSWORD </dev/tty
  echo >&2
fi
export BW_PASSWORD
BW_SESSION=$(bw unlock --passwordenv BW_PASSWORD --raw 2>/dev/null) || BW_SESSION=""
unset BW_PASSWORD
[[ -n "$BW_SESSION" ]] || die "couldn't unlock the vault (wrong master password?)"
export BW_SESSION
bw sync >/dev/null || die "bw sync failed"

# --- Folder ------------------------------------------------------------------
folder_id=$(bw list folders | jq -r --arg n "$folder_name" '[.[] | select(.name == $n)][0].id // empty')
if [[ -z "$folder_id" ]]; then
  if ((check)); then
    step "Would create the folder $folder_name"
  else
    folder_id=$(jq -n --arg n "$folder_name" '{name: $n}' | bw encode | bw create folder | jq -r .id)
    step "Created the folder $folder_name"
  fi
else
  step "Folder $folder_name exists"
fi

items='[]'
[[ -n "$folder_id" ]] && items=$(bw list items --folderid "$folder_id")

# Items this script made, by the Secrets Manager key they come from.
managed_id() { # $1 = secret key, $2 = item name (to adopt a hand-made one)
  jq -r --arg m "$marker" --arg k "$1" --arg n "$2" '
    def f($name): [(.fields // [])[] | select(.name == $name) | .value][0];
    ([.[] | select(f("managed-by") == $m and f("source") == $k)][0].id
     // [.[] | select(.type == 1 and .name == $n)][0].id) // empty' <<<"$items"
}

# --- Logins ------------------------------------------------------------------
created=0 updated=0 same=0
while IFS= read -r login; do
  key=$(jq -r .secret <<<"$login")
  name=$(jq -r .name <<<"$login")
  password=$(sm "$key")
  [[ -n "$password" ]] || continue
  id=$(managed_id "$key" "$name")
  if [[ -z "$id" ]]; then
    if ((check)); then
      echo "    Would create: $name"
    else
      jq -n --argjson l "$login" --arg f "$folder_id" --arg m "$marker" --arg pw "$password" '{
        organizationId: null, collectionIds: null, folderId: $f, type: 1,
        name: $l.name, notes: $l.notes, favorite: false, reprompt: 0,
        fields: [{name: "managed-by", value: $m, type: 0},
                 {name: "source", value: ("Secrets Manager: " + $l.secret), type: 0}],
        login: {username: $l.username, password: $pw, totp: null,
                uris: [$l.uris[] | {match: null, uri: .}]}}' \
        | bw encode | bw create item >/dev/null
      echo "    Created: $name"
    fi
    created=$((created + 1))
    continue
  fi
  current=$(jq --arg id "$id" '.[] | select(.id == $id)' <<<"$items")
  # Keep everything else on the item (TOTP, passkeys, other fields).
  desired=$(jq --argjson l "$login" --arg f "$folder_id" --arg m "$marker" --arg pw "$password" '
    .name = $l.name | .notes = $l.notes | .folderId = $f
    | .login.username = $l.username | .login.password = $pw
    | .login.uris = [$l.uris[] as $u | ((.login.uris // []) | map(select(.uri == $u)) | .[0]) // {match: null, uri: $u}]
    | .fields = ([(.fields // [])[] | select(.name != "managed-by" and .name != "source")]
                 + [{name: "managed-by", value: $m, type: 0},
                    {name: "source", value: ("Secrets Manager: " + $l.secret), type: 0}])' <<<"$current")
  view='{name, notes, folderId, u: .login.username, p: .login.password,
         uris: [.login.uris[]?.uri], fields: [(.fields // [])[] | {name, value}] | sort_by(.name)}'
  if [[ "$(jq -cS "$view" <<<"$current")" == "$(jq -cS "$view" <<<"$desired")" ]]; then
    same=$((same + 1))
    continue
  fi
  what=$(jq -rn --argjson a "$current" --argjson b "$desired" '
    [ (if $a.name != $b.name then "name" else empty end),
      (if $a.login.username != $b.login.username then "username" else empty end),
      (if $a.login.password != $b.login.password then "password" else empty end),
      (if [$a.login.uris[]?.uri] != [$b.login.uris[]?.uri] then "URLs" else empty end),
      (if $a.notes != $b.notes then "notes" else empty end),
      (if $a.folderId != $b.folderId then "folder" else empty end) ]
    | if length == 0 then "fields" else join(", ") end')
  if ((check)); then
    echo "    Would update $name: $what"
  else
    jq -c . <<<"$desired" | bw encode | bw edit item "$id" >/dev/null
    echo "    Updated $name: $what"
  fi
  updated=$((updated + 1))
done < <(jq -c '.logins[]' <<<"$wanted")
unset password

# --- Leftovers: managed items whose entry is gone ----------------------------
keys=$(jq -c '[.logins[].secret | "Secrets Manager: " + .]' <<<"$wanted")
leftovers=$(jq -r --arg m "$marker" --argjson k "$keys" '
  def f($name): [(.fields // [])[] | select(.name == $name) | .value][0];
  .[] | select(f("managed-by") == $m and (f("source") as $s | $k | index($s) | not))
  | "\(.id)\t\(.name)"' <<<"$items")
while IFS=$'\t' read -r id name; do
  [[ -n "$id" ]] || continue
  if ((check)); then
    echo "    Would offer to delete (no longer in vault-logins.json): $name"
    continue
  fi
  read -r -p "    $name is no longer in vault-logins.json. Move it to the trash? [y/N] " ans </dev/tty
  if [[ "$ans" =~ ^[Yy] ]]; then
    bw delete item "$id" >/dev/null
    echo "    Moved to the trash: $name"
  fi
done <<<"$leftovers"

echo
if ((check)); then
  echo "Check only, nothing changed: $created to create, $updated to update, $same unchanged."
else
  echo "Done: $created created, $updated updated, $same unchanged. Vault locked."
fi
