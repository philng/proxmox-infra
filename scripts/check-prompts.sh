#!/usr/bin/env bash
# shellcheck disable=SC2016 # the test snippets expand in the inner bash
# Checks that no script can hang waiting for an answer nobody can give
# (a Claude session over Remote Control has no terminal). Runs in CI and
# pre-commit; touches nothing outside a temp folder.
#   1. Every prompt goes through scripts/lib/ask.sh: a raw `read -p` or
#      `</dev/tty` elsewhere must sit behind ask_can_prompt and carry the
#      comment "# ask-guarded".
#   2. Without a terminal, each helper in ask.sh answers or stops (exit 3,
#      "NEEDS YOU:") within seconds.
set -euo pipefail
cd "$(dirname "$0")/.."

fail=0

# 1. Static: raw prompts only where marked as guarded.
raw=$(grep -nE '</dev/tty|\bread -r (-s )?-p' scripts/*.sh | grep -v '^scripts/check-prompts.sh:' | grep -v '# ask-guarded' | grep -v 'login_in=' || true)
if [[ -n "$raw" ]]; then
  echo "BLOCKED: a prompt that can hang without a terminal (use scripts/lib/ask.sh):" >&2
  while IFS= read -r l; do echo "  - $l" >&2; done <<<"$raw"
  fail=1
fi
for f in scripts/*.sh; do
  if grep -qE '\bask_(yn|value|secret|person|can_prompt|stop)\b' "$f" \
    && ! grep -q 'scripts/lib/ask.sh"' "$f"; then
    echo "BLOCKED: $f uses ask_* but doesn't source scripts/lib/ask.sh" >&2
    fail=1
  fi
done

# 2. Behaviour without a terminal: no controlling tty where setsid exists
# (Linux, CI), stdin from /dev/null, and Claude Code's marker set.
run() { # expected-exit expected-output snippet
  local want_rc=$1 want_out=$2 snippet=$3 out rc to=()
  if command -v timeout >/dev/null; then to=(timeout 10); elif command -v gtimeout >/dev/null; then to=(gtimeout 10); fi
  local ns=()
  command -v setsid >/dev/null && ns=(setsid)
  set +e
  out=$(env -u ASK_INTERACTIVE -u ASK_YES CLAUDECODE=1 ${to[@]+"${to[@]}"} ${ns[@]+"${ns[@]}"} \
    bash -c ". scripts/lib/ask.sh; $snippet" </dev/null 2>&1)
  rc=$?
  set -e
  if [[ "$rc" != "$want_rc" || "$out" != *"$want_out"* ]]; then
    echo "FAILED: $snippet" >&2
    echo "  wanted exit $want_rc and output containing '$want_out'; got exit $rc:" >&2
    while IFS= read -r l; do echo "    $l" >&2; done <<<"$out"
    fail=1
  fi
}
run 3 "NEEDS YOU: a yes/no answer" 'ask_yn "Apply?" N; echo unreachable'
run 3 "NEEDS YOU: a yes/no answer" 'ask_yn "Apply?" Y; echo unreachable'
run 0 "yes (ASK_YES=1)" 'ASK_YES=1 ask_yn "Apply?" N && echo said-yes'
run 0 "value=dflt" 'echo "value=$(ask_value "Address" dflt "use --node")"'
run 3 "use --node" 'ask_value "Address" "" "use --node"; echo unreachable'
run 0 "secret=[]" 'v=$(ask_secret "Token" some/key); echo "secret=[$v]"'
run 0 "Add it in the Bitwarden app as some/key" 'ask_secret "Token" some/key >/dev/null'
run 3 "NEEDS YOU: a sign-in" 'ask_person "a sign-in"; echo unreachable'
run 0 "" 'ASK_NONINTERACTIVE=1; ask_can_prompt && exit 1; exit 0'

if ((fail)); then exit 1; fi
echo "Prompts: OK (nothing waits for a terminal that isn't there)"
