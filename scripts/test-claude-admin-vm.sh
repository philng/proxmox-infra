#!/usr/bin/env bash
# Runs playbooks/claude-admin.yml against a fresh Debian 13 container, the
# way scripts/claude-admin-setup.sh runs it against the real VM: the preview
# (--check --diff), a run before GitHub accepts the deploy key, the preview
# after it does, the real run, then the real run again, which must change
# nothing. CI runs it on every change to the playbook or what it uses, so a
# package the cloud image lacks or a step that isn't idempotent fails here
# instead of on the VM.
#
#   scripts/test-claude-admin-vm.sh            # needs docker and the toolchain
#   KEEP=1 scripts/test-claude-admin-vm.sh     # leave the container running
#
# Nothing here reaches the node, a guest, GitHub's deploy keys or Bitwarden:
# the "repo" it clones is a copy of this checkout inside the container, and
# Claude Code stays signed out, so Remote Control isn't started.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo/ansible"

for t in docker ansible-playbook ssh-keygen git; do
  command -v "$t" >/dev/null || { echo "$t not found" >&2; exit 2; }
done

name=claude-admin-test
port=${PORT:-2222}
work=$(mktemp -d)
inv=$(mktemp inventory/.test-hosts.XXXXXX)
mv "$inv" "$inv.yml"
inv="$inv.yml"
made=()
# shellcheck disable=SC2329 # called by the EXIT trap below
cleanup() {
  rm -rf "$work" "$inv"
  for f in "${made[@]}"; do rm -f "$f"; done
  [[ -n "${KEEP:-}" ]] || docker rm -f "$name" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# The git-ignored files the playbook copies into the VM, from their examples.
home=inventory/group_vars/all/home.yml
ids=inventory/group_vars/all/bitwarden_ids.yml
hosts=inventory/hosts.yml
[[ -f "$home" ]] || { cp "$home.example" "$home"; made+=("$home"); }
[[ -f "$ids" ]] || { printf 'bitwarden_ids: {}\n' >"$ids"; made+=("$ids"); }
sed -E 's/^([[:space:]]*)# (claude-admin: \{\})[[:space:]]*$/\1\2/' inventory/hosts.yml.example >"$inv"
[[ -f "$hosts" ]] || { cp "$inv" "$hosts"; made+=("$hosts"); }

echo "==> A fresh Debian 13 machine"
ssh-keygen -q -t ed25519 -N "" -f "$work/key"
cp "$repo/tests/claude-admin-vm/Dockerfile" "$work/"
docker build -q -t "$name" "$work" >/dev/null
docker rm -f "$name" >/dev/null 2>&1 || true
docker run -d --name "$name" --privileged --cgroupns=host \
  -v /sys/fs/cgroup:/sys/fs/cgroup:rw -p "127.0.0.1:$port:22" "$name" >/dev/null

# The "GitHub" repo: this checkout's HEAD as main, readable by anyone in there.
git init -q --bare "$work/proxmox-infra.git"
git -C "$repo" push -q "$work/proxmox-infra.git" HEAD:refs/heads/main
docker cp "$work/proxmox-infra.git" "$name:/srv/proxmox-infra.git"
docker exec "$name" chmod -R a+rX /srv/proxmox-infra.git

ssh_args=(-i "$work/key" -p "$port" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)
for _ in $(seq 60); do
  ssh "${ssh_args[@]}" -o BatchMode=yes admin@127.0.0.1 true 2>/dev/null && break
  sleep 1
done

export ANSIBLE_INVENTORY="$inv"
export ANSIBLE_HOST_KEY_CHECKING=false
export ANSIBLE_LOCALHOST_WARNING=false
run() {
  ansible-playbook playbooks/claude-admin.yml \
    -e ansible_host=127.0.0.1 -e ansible_port="$port" -e ansible_user=admin \
    -e ansible_ssh_private_key_file="$work/key" \
    -e "ansible_ssh_common_args='-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null'" \
    -e claude_admin_repo=/srv/proxmox-infra.git \
    "$@"
}

fail=0
echo "==> The preview on a new VM (--check --diff)"
if ! run --check --diff; then
  echo "FAIL  the preview stopped on a new VM" >&2
  fail=1
fi

# As in scripts/claude-admin-setup.sh: step 5 runs before GitHub has the
# deploy key, so the first real run can't clone; the preview at step 8 then
# finds the account and the key but no clone yet.
echo "==> A real run before GitHub accepts the deploy key"
run -e claude_admin_repo=/srv/not-there.git || { echo "FAIL  the run without the repo" >&2; exit 1; }

echo "==> The preview once the key works (account there, nothing cloned yet)"
if ! run --check --diff; then
  echo "FAIL  the preview before the first clone" >&2
  fail=1
fi

echo "==> The real run"
run || { echo "FAIL  the real run" >&2; exit 1; }

echo "==> Again: nothing may change"
out=$(run | tee /dev/stderr) || { echo "FAIL  the second run" >&2; exit 1; }
if ! grep -Eq 'claude-admin +: ok=[0-9]+ +changed=0 ' <<<"$out"; then
  echo "FAIL  the second run changed something (above): the playbook isn't idempotent" >&2
  fail=1
fi

echo "==> The preview again, now that it's set up"
run --check --diff || { echo "FAIL  the preview on a set-up VM" >&2; fail=1; }

((fail == 0)) && echo "OK    claude-admin.yml works on a fresh Debian 13 machine and re-runs cleanly."
exit "$fail"
