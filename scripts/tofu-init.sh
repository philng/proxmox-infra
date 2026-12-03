#!/usr/bin/env bash
# Run `tofu init` in tofu/ only when it's needed: the first run, a missing
# lock file, or a provider change in versions.tf. Called by check-plan.sh,
# adopt-guests.sh and apply.sh, so you never have to run it by hand.
#   scripts/tofu-init.sh           # init if needed
#   scripts/tofu-init.sh --force   # always init
set -euo pipefail
cd "$(dirname "$0")/../tofu"

stamp=.terraform/.proxmox-infra-init
need=0
[[ "${1:-}" == "--force" ]] && need=1
[[ -d .terraform/providers && -f .terraform.lock.hcl && -f "$stamp" ]] || need=1
if ((!need)) && [[ versions.tf -nt "$stamp" || .terraform.lock.hcl -nt "$stamp" ]]; then
  need=1
fi
((need)) || exit 0

: "${TF_VAR_state_passphrase:?run: source scripts/load-secrets.sh}"
had_lock=0
[[ -f .terraform.lock.hcl ]] && had_lock=1

echo "Running tofu init (downloads the providers the first time)..."
log=$(mktemp)
trap 'rm -f -- "$log"' EXIT
if ! tofu init -input=false >"$log" 2>&1; then
  cat "$log" >&2
  echo "ERROR: tofu init failed (output above)" >&2
  exit 1
fi
touch "$stamp"

if ((!had_lock)); then
  echo "Created tofu/.terraform.lock.hcl. Commit it so every run uses the same provider versions:"
  echo "  git add tofu/.terraform.lock.hcl && git commit -m 'Add tofu lock file'"
fi
