#!/usr/bin/env bash
# Offline Ansible checks, safe for pre-commit and CI. Nothing here connects
# to the node, a guest or Bitwarden.
#
#   scripts/check-ansible.sh
#
# Uses a throwaway copy of inventory/hosts.yml.example (with the optional
# VMs turned on), so it works on a fresh clone and never reads your own
# hosts.yml. For every playbook it checks:
#   1. the syntax (imports and includes resolve),
#   2. that every play matches at least one host (a typo in `hosts:` would
#      otherwise run nothing and still "pass"),
#   3. that the task list loads (task names, tags, imported task files).
# Then it renders how Ansible reaches each host (VIA_LAN=1 and VIA_LAN=0),
# and runs the regression tests in ansible/tests/ on localhost.
#
# Needs ansible-playbook and the collections (scripts/bootstrap.sh).
set -euo pipefail
cd "$(dirname "$0")/../ansible"

for t in ansible-playbook ansible-inventory ansible; do
  command -v "$t" >/dev/null || { echo "$t not found: run scripts/bootstrap.sh" >&2; exit 2; }
done

# The copy sits next to hosts.yml so group_vars/ and host_vars/ still apply.
inv=$(mktemp inventory/.check-hosts.XXXXXX)
mv "$inv" "$inv.yml"
inv="$inv.yml"
# home.yml (your addresses, git-ignored) from the example when it's missing.
home=inventory/group_vars/all/home.yml
made_home=0
[[ -f "$home" ]] || { cp "$home.example" "$home"; made_home=1; }
cleanup() {
  rm -f "$inv"
  if ((made_home)); then rm -f "$home"; fi
}
trap cleanup EXIT
# Turn on hosts the example leaves commented out (e.g. `# fedora: {}`).
sed -E 's/^([[:space:]]*)# ([a-z0-9_-]+: \{\})[[:space:]]*$/\1\2/' inventory/hosts.yml.example >"$inv"

export ANSIBLE_INVENTORY="$inv"
export ANSIBLE_INVENTORY_UNPARSED_FAILED=true
export ANSIBLE_LOCALHOST_WARNING=false
fail=0

echo "Inventory:"
if ! ansible-inventory --graph; then
  echo "BLOCKED: the example inventory doesn't parse" >&2
  exit 1
fi

for pb in playbooks/*.yml; do
  if ! out=$(ansible-playbook --syntax-check "$pb" 2>&1); then
    echo "FAIL  $pb: syntax" >&2
    echo "$out" >&2
    fail=1
    continue
  fi
  if ! out=$(ansible-playbook --list-hosts --list-tasks "$pb" 2>&1); then
    echo "FAIL  $pb: task list doesn't load" >&2
    echo "$out" >&2
    fail=1
    continue
  fi
  empty=$(awk '/^  play #/ { play = $0 } /^    hosts \(0\):/ { print play }' <<<"$out")
  if [[ -n "$empty" ]]; then
    echo "FAIL  $pb: a play matches no host in hosts.yml.example:" >&2
    while IFS= read -r l; do echo "       $l" >&2; done <<<"$empty"
    fail=1
    continue
  fi
  echo "ok    $pb"
done

# How each host is reached: these are templated from group_vars/host_vars on
# every run, so a broken expression here breaks every playbook.
for via_lan in 1 0; do
  if ! out=$(VIA_LAN=$via_lan ansible all -o -m ansible.builtin.debug \
    -a 'msg={{ [ansible_host, ansible_user | default(""), ansible_connection | default("ssh")] }}' 2>&1); then
    echo "FAIL  connection vars with VIA_LAN=$via_lan:" >&2
    echo "$out" >&2
    fail=1
  else
    echo "ok    connection vars render with VIA_LAN=$via_lan"
  fi
done

# Regression tests: small localhost playbooks for filters and expressions
# that have broken before. Each one fails on a wrong answer.
for t in tests/*.yml; do
  [[ -e "$t" ]] || continue
  if out=$(ansible-playbook -i localhost, -c local "$t" 2>&1); then
    echo "ok    $t"
  else
    echo "FAIL  $t" >&2
    echo "$out" >&2
    fail=1
  fi
done

if ((fail)); then exit 1; fi
echo "Ansible checks passed."
