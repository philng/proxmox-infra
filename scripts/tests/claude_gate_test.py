"""Offline tests for ansible/playbooks/files/claude-gate.py (no Proxmox needed).

Run: python3 -I scripts/tests/claude_gate_test.py   (pre-commit runs it)
pct, qm, pveum and sudo are replaced with fakes; files go to a temp folder.
"""
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import time
import types

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "..", "..", "ansible", "playbooks", "files", "claude-gate.py")
spec = importlib.util.spec_from_file_location("claude_gate", SRC)
g = importlib.util.module_from_spec(spec)
spec.loader.exec_module(g)

tmp = tempfile.mkdtemp()
g.CONFIG = os.path.join(tmp, "config.json")
g.STATE_DIR = os.path.join(tmp, "run")
g.WINDOW = g.STATE_DIR + "/window.json"
g.TOKEN = g.STATE_DIR + "/api-token"
g.ROOT_KEYS = g.STATE_DIR + "/keys/root"
g.SECRETS_DIR = os.path.join(tmp, "secrets")
os.makedirs(g.SECRETS_DIR)
with open(os.path.join(g.SECRETS_DIR, "state-passphrase"), "w") as f:
    f.write("pass")
with open(g.CONFIG, "w") as f:
    json.dump({"guests": [101, 102, 103], "minutes_default": 60, "minutes_max": 240,
               "node_minutes_max": 30, "tofu_user": "tofu@pve", "tofu_role": "TofuGuests",
               "vm_address": "192.0.2.10", "root_window_public_key": "ssh-ed25519 AAAAtest vm",
               "pool_paths": ["/mnt/media", "/tank"]}, f)

logs = []
g.log = lambda role, msg: logs.append(f"{role}: {msg}")
calls = []
CONFIGS = {"101": "arch: amd64\nhostname: adguard\n", "102": "hostname: tandoor\nmp0: /tank/x,mp=/x\n"}


def fake_run(argv, **kw):
    calls.append(argv)
    tool = os.path.basename(argv[0])
    if tool == "pveum" and argv[1:4] == ["user", "token", "add"]:
        return types.SimpleNamespace(returncode=0, stdout=json.dumps({"value": "uuid-1"}), stderr="")
    if tool == "pct" and argv[1] == "config":
        c = CONFIGS.get(argv[2])
        return types.SimpleNamespace(returncode=0 if c else 2, stdout=c or "", stderr="")
    return types.SimpleNamespace(returncode=0, stdout="", stderr="")


g.subprocess = types.SimpleNamespace(run=fake_run)
execs = []


def fake_execv(path, argv):
    execs.append((path, argv))
    raise SystemExit(0)


g.os.execv = fake_execv
failures = []


def expect(name, fn, code=None, exec_=None):
    execs.clear()
    try:
        fn()
        got = None
    except SystemExit as e:
        got = e.code
    if code is not None and got != code:
        failures.append(f"{name}: exit {got}, wanted {code}")
    if exec_ is not None and (not execs or execs[-1][1] != exec_):
        failures.append(f"{name}: ran {execs[-1][1] if execs else None}, wanted {exec_}")
    if exec_ is None and code == 126 and execs:
        failures.append(f"{name}: should not run anything, ran {execs}")


def as_ssh(cmd, fn):
    def run():
        os.environ["SSH_ORIGINAL_COMMAND"] = cmd
        return fn()
    return run


# The gate maps what Ansible sends to the guest helper, and refuses the rest.
ansible_cmd = "sudo /usr/sbin/pct exec 103 -- /bin/sh -c 'echo ~ && sleep 0'"
expect("gate: ansible pct exec", as_ssh(ansible_cmd, g.gate), 0,
       ["sudo", "-n", g.GUEST, "exec", "103", "/bin/sh -c 'echo ~ && sleep 0'"])
expect("gate: status", as_ssh("status", g.gate), 0, ["sudo", "-n", g.GUEST, "status"])
expect("gate: pct config", as_ssh("pct config 101", g.gate), 0, ["sudo", "-n", g.GUEST, "read", "pct", "config", "101"])
for bad in ["", "bash", "zfs list", "zpool status", "pct set 101 -mp0 /tank", "sudo -i", "pvesm status", "rm -rf /"]:
    expect(f"gate refuses {bad!r}", as_ssh(bad, g.gate), 126)

# The guest helper: reads always, exec only in a window, allowed guests only.
expect("guest: read config", lambda: g.guest(["read", "pct", "config", "101"]), None)
expect("guest: read set", lambda: g.guest(["read", "pct", "set", "101"]), 126)
expect("guest: exec while locked", lambda: g.guest(["exec", "101", "true"]), 126)
expect("guest: secrets while locked", lambda: g.guest(["secrets"]), 126)

g.open_window(500, "guests", "test")
w = json.load(open(g.WINDOW))
if not (w["level"] == "guests" and w["until"] - time.time() <= 240 * 60 + 1):
    failures.append(f"window not capped at 240 min: {w}")
if os.path.exists(g.ROOT_KEYS):
    failures.append("guest-level window wrote a root key")
if open(g.TOKEN).read() != "tofu@pve!claude-window=uuid-1":
    failures.append("token not saved")
if not any(c[1:4] == ["user", "token", "add"] and "--expire" in c for c in calls):
    failures.append("token not created with --expire")
expect("guest: exec 101 unlocked", lambda: g.guest(["exec", "101", "true"]), 0,
       ["pct", "exec", "101", "--", "/bin/sh", "-c", "true"])
expect("guest: exec 100 (fileserver)", lambda: g.guest(["exec", "100", "true"]), 126)
expect("guest: exec 102 (bind mount)", lambda: g.guest(["exec", "102", "true"]), 126)
expect("guest: exec 110 (not listed)", lambda: g.guest(["exec", "110", "true"]), 126)
expect("root: guests-level window", as_ssh("pveversion", g.root), 126)

g.open_window(500, "node", "test")
key = open(g.ROOT_KEYS).read()
if 'expiry-time="' not in key or 'from="192.0.2.10"' not in key or "claude-root-gate" not in key:
    failures.append(f"root key entry missing a limit: {key}")
if json.load(open(g.WINDOW))["until"] - time.time() > 30 * 60 + 1:
    failures.append("node window not capped at 30 min")
expect("root: allowed", as_ssh("pveversion", g.root), 0, ["bash", "-c", "pveversion"])
for bad in ["zfs snapshot tank@x", "zpool list", "ls /mnt/media", "pvesm set local-zfs", ""]:
    expect(f"root refuses {bad!r}", as_ssh(bad, g.root), 126)

g.close_window("test")
for p in (g.WINDOW, g.TOKEN, g.ROOT_KEYS):
    if os.path.exists(p):
        failures.append(f"{p} left after close")
expect("guest: exec after close", lambda: g.guest(["exec", "101", "true"]), 126)

# Expired windows count as closed even before the timer runs.
with open(g.WINDOW, "w") as f:
    json.dump({"level": "guests", "until": int(time.time()) - 1}, f)
expect("guest: exec in an expired window", lambda: g.guest(["exec", "101", "true"]), 126)

if failures:
    print("claude-gate tests FAILED:")
    for f in failures:
        print("  -", f)
    sys.exit(1)
print(f"claude-gate tests: OK ({len(logs)} log lines)")
