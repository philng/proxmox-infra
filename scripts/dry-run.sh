#!/usr/bin/env bash
# shellcheck disable=SC2016  # single-quoted strings below are jq filters
# Preview everything against the live node without changing it: the step
# before scripts/apply.sh or a real playbook run (docs/TESTING.md).
#
#   scripts/dry-run.sh                      # tofu plan + every playbook below
#   scripts/dry-run.sh users.yml tailscale  # only these playbooks (and tofu)
#   scripts/dry-run.sh --no-tofu users      # playbooks only
#   scripts/dry-run.sh --no-ansible         # tofu plan only
#   scripts/dry-run.sh --limit adguard      # passed on to ansible-playbook
#
# 1. scripts/check-plan.sh: `tofu plan`, refused if it would delete,
#    replace or touch storage. Prints what would change, then deletes the
#    plan file, so nothing is left to apply by accident.
# 2. Each playbook with --check --diff, one at a time, logged to
#    .dry-run/<time>/<playbook>.log. A failure doesn't stop the others.
# 3. A summary, and a warning if the preview changed files in the repo
#    (a few tasks rewrite the repo's own copy of a config on purpose).
#
# Nothing here applies a plan or runs a playbook for real. Settings come from
# .env and Bitwarden, the same way scripts/apply.sh gets them.
set -euo pipefail

# Previewable playbooks, in the order a fresh node runs them. Left out:
# rotate-credentials.yml (on demand only), app-config-pull.yml and
# ssh-keys.yml (they write to this computer, not the node) and fedora.yml
# (its first steps are raw commands, which --check skips, so it can't be
# previewed; test it on a throwaway VM instead).
default_playbooks=(lxc-template vm-media proxmox-host claude-gate lxc-guests users tailscale firewall app-config tandoor workout updates haos)

tofu=1
ansible=1
playbooks=()
ansible_args=()
while (($#)); do
  case $1 in
    --no-tofu) tofu=0 ;;
    --no-ansible) ansible=0 ;;
    --limit | -l) ansible_args+=(--limit "${2:?--limit needs a host}"); shift ;;
    --limit=*) ansible_args+=("$1") ;;
    -h | --help) sed -n '2,21p' "$0"; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) playbooks+=("${1%.yml}") ;;
  esac
  shift
done
((${#playbooks[@]})) || playbooks=("${default_playbooks[@]}")

repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo"
for pb in "${playbooks[@]}"; do
  [[ -f "ansible/playbooks/$pb.yml" ]] || { echo "No such playbook: ansible/playbooks/$pb.yml" >&2; exit 2; }
  case $pb in
    rotate-credentials | app-config-pull | ssh-keys)
      echo "$pb.yml isn't part of a dry run (see the top of scripts/dry-run.sh)" >&2
      exit 2
      ;;
  esac
done

# Same environment as scripts/apply.sh: Bitwarden secrets, then .env wins.
if [[ -z "${TF_VAR_state_passphrase:-}" || -z "${BW_API_URL:-}" || -z "${BWS_ACCESS_TOKEN:-}" ]]; then
  # shellcheck disable=SC1091
  source "$repo/scripts/load-secrets.sh"
fi
if [[ -f "$repo/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$repo/.env"
  set +a
fi

before=$(git status --porcelain --untracked-files=all)
results=()
fail=0

# --- 1. tofu plan -----------------------------------------------------------
if ((tofu)); then
  printf '\n==> tofu plan (scripts/check-plan.sh)\n'
  "$repo/scripts/doctor.sh" --tofu --quiet || exit 1
  if CHECK_PLAN_CALLER=1 "$repo/scripts/check-plan.sh"; then
    changes=$(cd tofu && tofu show -json safe.tfplan | jq -r '.resource_changes[]?
      | select(.change.actions != ["no-op"] and .change.actions != ["read"])
      | "\(.change.actions | join(",")) \(.address)"')
    rm -f tofu/safe.tfplan
    if [[ -z "$changes" ]]; then
      results+=("ok    tofu plan: no changes")
    else
      results+=("ok    tofu plan: $(wc -l <<<"$changes" | tr -d ' ') change(s), none blocked")
      echo "Would change:"
      while IFS= read -r l; do echo "  $l"; done <<<"$changes"
    fi
  else
    rm -f tofu/safe.tfplan
    results+=("FAIL  tofu plan: blocked or failed (output above)")
    fail=1
  fi
fi

# --- 2. Playbooks in check mode ----------------------------------------------
if ((ansible)); then
  logs="$repo/.dry-run/$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$logs"
  for pb in "${playbooks[@]}"; do
    printf '\n==> ansible-playbook playbooks/%s.yml --check --diff\n' "$pb"
    log="$logs/$pb.log"
    if (cd ansible && ansible-playbook "playbooks/$pb.yml" --check --diff ${ansible_args[@]+"${ansible_args[@]}"}) 2>&1 | tee "$log"; [[ ${PIPESTATUS[0]} -eq 0 ]]; then
      would=$(awk '/^PLAY RECAP/ { r = 1; next }
        r && match($0, /changed=[0-9]+/) { s += substr($0, RSTART + 8, RLENGTH - 8) }
        END { print s + 0 }' "$log")
      results+=("ok    $pb.yml: $would task(s) would change")
    else
      results+=("FAIL  $pb.yml: see $log")
      fail=1
    fi
  done
fi

# --- 3. Summary ---------------------------------------------------------------
after=$(git status --porcelain --untracked-files=all)
printf '\n==> Dry run summary\n'
for r in "${results[@]}"; do echo "  $r"; done
touched=$(diff <(echo "$before") <(echo "$after") | sed -n 's/^> ...//p' | grep -v '^\.dry-run/' || true)
if [[ -n "$touched" ]]; then
  echo
  echo "The preview changed these repo files (review with git diff):"
  while IFS= read -r l; do echo "  $l"; done <<<"$touched"
fi
((ansible)) && echo && echo "Logs: ${logs#"$repo"/}/"
echo "Nothing was applied. To make these changes: scripts/apply.sh, then the playbooks without --check."
exit "$fail"
