#!/usr/bin/env bash
# Change one setting in ansible/inventory/group_vars/all/home.yml (your
# addresses and the guests' MACs, git-ignored), and update Bitwarden's copy
# (home/settings). Values are JSON. Safe to re-run.
#
#   scripts/home-set.sh lan_gateway '"192.0.2.1"'
#   scripts/home-set.sh home_lan_cidrs '["198.51.100.0/24"]'
#   scripts/home-set.sh guest_macs.tandoor '"BC:24:11:00:00:03"'
#   scripts/home-set.sh guest_macs                    # print the current value
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
home="$repo/ansible/inventory/group_vars/all/home.yml"
[[ $# -ge 1 && $# -le 2 ]] || { sed -n '2,9p' "$0" >&2; exit 2; }
[[ -f "$home" ]] || { echo "No home.yml yet. Run scripts/setup-bitwarden.sh first." >&2; exit 1; }
py=python3
[[ -x "$repo/.venv/bin/python" ]] && py="$repo/.venv/bin/python" # has PyYAML (Ansible's)

before=$(cat "$home")
HOME_VALUE="${2-}" "$py" -I - "$home" "$1" "$#" <<'PY'
import json, os, sys, yaml
path, key, argc = sys.argv[1], sys.argv[2], int(sys.argv[3])
data = yaml.safe_load(open(path)) or {}
parts = key.split(".")
node = data
for p in parts[:-1]:
    node = node.setdefault(p, {})
if argc == 1:
    print(json.dumps(node.get(parts[-1])))
    sys.exit(0)
node[parts[-1]] = json.loads(os.environ["HOME_VALUE"])
head = ""
for l in open(path):  # keep the comment block at the top
    if not l.startswith("#"):
        break
    head += l
open(path, "w").write(head + yaml.safe_dump(data, sort_keys=False, default_flow_style=False))
PY
(($# == 1)) && exit 0
if [[ "$(cat "$home")" != "$before" ]]; then
  echo "Updated $1 in home.yml."
  if command -v bws-kit >/dev/null && project=$(bws-kit creds get BWS_PROJECT_ID 2>/dev/null) && [[ -n "$project" ]]; then
    BWS_KIT_SERVICE=proxmox-infra BWS_KIT_ENV_FILE="$repo/.env" bws-kit put home/settings --stdin -p "$project" <"$home" >/dev/null \
      && echo "Saved to Bitwarden (home/settings)."
  else
    echo "Bitwarden's copy updates on the next scripts/setup-bitwarden.sh."
  fi
fi
