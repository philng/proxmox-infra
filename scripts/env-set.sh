#!/usr/bin/env bash
# Set one setting in .env, replacing the existing (or commented-out) line.
# Safe to re-run: the same value leaves .env unchanged.
#
#   scripts/env-set.sh TF_VAR_haos_enabled true
#   scripts/env-set.sh TF_VAR_haos_enabled        # print the current value
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
env_file="$repo/.env"
[[ $# -ge 1 && $# -le 2 ]] || { sed -n '2,7p' "$0" >&2; exit 2; }
[[ "$1" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "not a variable name: $1" >&2; exit 2; }
[[ -f "$env_file" ]] || { echo "No .env yet. Run scripts/bootstrap.sh first." >&2; exit 1; }

if [[ $# -eq 1 ]]; then
  sed -n -E "s/^[[:space:]]*$1=\"?([^\"]*)\"?[[:space:]]*$/\1/p" "$env_file" | head -1
  exit 0
fi
[[ "$2" != *'"'* && "$2" != *$'\n'* ]] || { echo "values can't contain quotes or newlines" >&2; exit 2; }

ENV_VALUE="$2" python3 -I - "$env_file" "$1" <<'PY'
import os, re, sys
path, key, value = sys.argv[1], sys.argv[2], os.environ["ENV_VALUE"]
lines = open(path).read().splitlines()
new = f'{key}="{value}"'
pat = re.compile(r'\s*#?\s*' + re.escape(key) + r'=')
for i, line in enumerate(lines):
    if pat.match(line):
        if lines[i] == new:
            sys.exit(0)
        lines[i] = new
        break
else:
    lines.append(new)
open(path, "w").write("\n".join(lines) + "\n")
print(f"Set {key} in .env")
PY
