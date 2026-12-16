#!/usr/bin/python3 -I
"""The node side of the Claude admin VM's access (docs/CLAUDE-ADMIN.md).

Installed on the Proxmox node by ansible/playbooks/claude-gate.yml as
/usr/local/lib/claude-gate.py, and run in four roles:

  gate    forced command for the `claude` user (the VM's key). Logs every
          command, then passes allowed ones to `guest` through sudo.
  guest   runs as root (sudo). Reads are always allowed; `pct exec` into an
          allowed guest only while a window is open. Never VMID 100, never a
          guest with a host bind mount, never anything else.
  window  runs as root (sudo) for the `claude-unlock` user (your phone and
          Mac): `on [minutes] [node]`, `off`, `status`. Opening a window
          makes a Proxmox API token that expires with it and, for `node`, a
          root key entry for the VM that expires with it too.
  root    forced command on that root key entry: logs every command and
          refuses ZFS tools and the pool paths, else runs it.

Nothing here changes storage. Settings: /etc/claude-gate/config.json.
"""
import json
import os
import re
import shlex
import subprocess
import sys
import syslog
import time

CONFIG = "/etc/claude-gate/config.json"
STATE_DIR = "/run/claude-gate"
WINDOW = STATE_DIR + "/window.json"
TOKEN = STATE_DIR + "/api-token"
ROOT_KEYS = STATE_DIR + "/keys/root"
SECRETS_DIR = "/etc/claude-gate/secrets"
GUEST = "/usr/local/sbin/claude-guest"
TOKEN_ID = "claude-window"
LOG_MAX = 300


def config():
    with open(CONFIG) as f:
        return json.load(f)


def log(role, msg):
    syslog.openlog("claude-gate", syslog.LOG_PID, syslog.LOG_AUTH)
    syslog.syslog(syslog.LOG_NOTICE, f"{role}: {msg}")


def short(cmd):
    cmd = cmd.replace("\n", " ")
    return cmd if len(cmd) <= LOG_MAX else cmd[:LOG_MAX] + f"... ({len(cmd)} chars)"


def refuse(role, why, cmd=""):
    log(role, f"REFUSED ({why}): {short(cmd)}")
    print(f"claude-gate: refused: {why}", file=sys.stderr)
    sys.exit(126)


# --- the window -------------------------------------------------------------

def read_window():
    try:
        with open(WINDOW) as f:
            w = json.load(f)
    except (OSError, ValueError):
        return None
    if w.get("until", 0) <= time.time():
        return None
    return w


def window_status():
    w = read_window()
    if not w:
        return {"open": False}
    return {"open": True, "level": w["level"], "until": w["until"],
            "minutes_left": max(0, int((w["until"] - time.time()) // 60)), "by": w.get("by", "")}


def pveum(*args, check=True):
    return subprocess.run(["/usr/sbin/pveum", *args], capture_output=True, text=True, check=check)


def close_window(by):
    """Ends the window: no token, no root key, no state. Safe to repeat."""
    for path in (WINDOW, TOKEN, ROOT_KEYS):
        try:
            os.remove(path)
        except FileNotFoundError:
            pass
    cfg = config()
    pveum("user", "token", "remove", cfg["tofu_user"], TOKEN_ID, check=False)
    log("window", f"closed by {by}")


def open_window(minutes, level, by):
    cfg = config()
    limit = cfg["node_minutes_max"] if level == "node" else cfg["minutes_max"]
    minutes = max(1, min(minutes, limit))
    until = int(time.time()) + minutes * 60
    os.makedirs(STATE_DIR + "/keys", mode=0o755, exist_ok=True)
    os.chmod(STATE_DIR, 0o755)

    # A fresh API token that Proxmox itself expires at the window's end.
    user = cfg["tofu_user"]
    pveum("user", "token", "remove", user, TOKEN_ID, check=False)
    out = pveum("user", "token", "add", user, TOKEN_ID, "--privsep", "1",
                "--expire", str(until), "--comment", "Claude admin window (claude-gate)",
                "--output-format", "json").stdout
    value = json.loads(out)["value"]
    pveum("acl", "modify", "/", "--tokens", f"{user}!{TOKEN_ID}", "--roles", cfg["tofu_role"])
    fd = os.open(TOKEN, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(f"{user}!{TOKEN_ID}={value}")

    # Root for the VM, only at the node level, and only until the window ends:
    # sshd itself stops accepting the key at expiry-time.
    if level == "node":
        key = cfg.get("root_window_public_key", "").strip()
        if not key:
            close_window("open_window (no root window key)")
            sys.exit("No root window key (claude/root-window-public-key) on the node yet.")
        stamp = time.strftime("%Y%m%d%H%M", time.gmtime(until)) + "Z"
        opts = [f'expiry-time="{stamp}"', 'command="/usr/local/sbin/claude-root-gate"',
                "no-agent-forwarding", "no-port-forwarding", "no-X11-forwarding"]
        if cfg.get("vm_address"):
            opts.insert(0, f'from="{cfg["vm_address"]}"')
        with open(ROOT_KEYS + ".tmp", "w") as f:
            f.write(",".join(opts) + " " + key + "\n")
        os.chmod(ROOT_KEYS + ".tmp", 0o644)
        os.replace(ROOT_KEYS + ".tmp", ROOT_KEYS)
    else:
        try:
            os.remove(ROOT_KEYS)
        except FileNotFoundError:
            pass

    fd = os.open(WINDOW, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump({"level": level, "until": until, "by": by}, f)
    log("window", f"opened by {by}: level={level}, {minutes} min")
    return window_status()


# --- guests -----------------------------------------------------------------

def guest_allowed(cfg, vmid):
    if not re.fullmatch(r"[0-9]{3,9}", vmid):
        return "not a VMID"
    if int(vmid) not in cfg["guests"]:
        return f"VMID {vmid} isn't one Claude may touch"
    conf = subprocess.run(["/usr/sbin/pct", "config", vmid], capture_output=True, text=True)
    if conf.returncode != 0:
        return f"no container {vmid}"
    # A bind mount (mpN: /host/path,...) reaches the node's own storage.
    for line in conf.stdout.splitlines():
        if re.match(r"^mp\d+:\s*/", line):
            return f"container {vmid} has a host bind mount"
    return None


def guest(args):
    """Runs as root via sudo. args come from the gate, but are checked again."""
    cfg = config()
    if not args:
        refuse("guest", "no command")
    cmd, rest = args[0], args[1:]
    if cmd == "status":
        print(json.dumps(window_status()))
        return 0
    if cmd == "lock":
        close_window("the VM")
        print(json.dumps(window_status()))
        return 0
    if cmd == "read" and rest:
        tool, sub = rest[0], rest[1:]
        if tool in ("pct", "qm") and sub and sub[0] in ("list", "status", "config"):
            if sub[0] != "list" and (len(sub) != 2 or not re.fullmatch(r"[0-9]{3,9}", sub[1])):
                refuse("guest", "bad arguments", " ".join(rest))
            if sub[0] == "list" and len(sub) != 1:
                refuse("guest", "bad arguments", " ".join(rest))
            out = subprocess.run([f"/usr/sbin/{tool}", *sub], capture_output=True, text=True)
            text = out.stdout
            if sub[0] == "config":  # cloud-init passwords stay on the node
                text = re.sub(r"(?m)^(cipassword:).*$", r"\1 (hidden)", text)
            sys.stdout.write(text)
            sys.stderr.write(out.stderr)
            return out.returncode
        refuse("guest", "not an allowed read", " ".join(rest))
    w = read_window()
    if cmd == "exec" and len(rest) == 2:
        vmid, shell_cmd = rest
        if not w:
            refuse("guest", "locked (tap Unlock Claude first)", f"exec {vmid}")
        why = guest_allowed(cfg, vmid)
        if why:
            refuse("guest", why, f"exec {vmid}")
        log("guest", f"exec {vmid} ({w['level']} window): {short(shell_cmd)}")
        os.execv("/usr/sbin/pct", ["pct", "exec", vmid, "--", "/bin/sh", "-c", shell_cmd])
    if cmd == "secrets":
        if not w:
            refuse("guest", "locked (tap Unlock Claude first)", "secrets")
        out = {}
        for name in sorted(os.listdir(SECRETS_DIR)) if os.path.isdir(SECRETS_DIR) else []:
            with open(os.path.join(SECRETS_DIR, name)) as f:
                out[name] = f.read().strip()
        if os.path.exists(TOKEN):
            with open(TOKEN) as f:
                out["proxmox-api-token"] = f.read().strip()
        out["until"] = w["until"]
        log("guest", f"secrets released ({', '.join(k for k in out if k != 'until')})")
        print(json.dumps(out))
        return 0
    refuse("guest", "unknown command", " ".join(args))


# --- the four roles ---------------------------------------------------------

PCT_EXEC = re.compile(r"^(?:sudo\s+(?:-\S+\s+)*)?(?:/usr/sbin/)?pct\s+exec\s+(\S+)\s+--\s+(.*)$", re.S)


def gate():
    """Forced command for `claude`. Nothing runs without going through here."""
    cmd = os.environ.get("SSH_ORIGINAL_COMMAND", "").strip()
    log("gate", f"from {os.environ.get('SSH_CLIENT', '?').split(' ')[0]}: {short(cmd)}")
    if not cmd:
        refuse("gate", "no interactive shell")
    m = PCT_EXEC.match(cmd)
    if m:  # what Ansible's pct connection sends
        args = ["exec", m.group(1), m.group(2)]
    else:
        try:
            words = shlex.split(cmd)
        except ValueError:
            refuse("gate", "can't parse", cmd)
        if words in (["status"], ["lock"], ["secrets"]):
            args = words
        elif words[:1] in (["pct"], ["qm"]) and words[1:2] in (["list"], ["status"], ["config"]):
            args = ["read", *words]
        else:
            refuse("gate", "not allowed", cmd)
    os.execv("/usr/bin/sudo", ["sudo", "-n", GUEST, *args])


def window(args):
    """Root, for `claude-unlock`: on [minutes] [node] | off | status | expire."""
    by = "?"
    if len(args) >= 2 and args[0] == "--device" and re.fullmatch(r"[A-Za-z0-9_.-]{1,32}", args[1]):
        by, args = args[1], args[2:]
    words = shlex.split(os.environ.get("SSH_ORIGINAL_COMMAND", "")) if not args else args
    cfg = config()
    if not words or words == ["status"]:
        print(json.dumps(window_status()))
        return 0
    if words == ["expire"]:  # the timer
        try:
            with open(WINDOW) as f:
                until = json.load(f).get("until", 0)
        except (OSError, ValueError):
            until = None
        if until is not None and until <= time.time():
            close_window("expiry")
        return 0
    if words == ["off"]:
        close_window(by)
        print(json.dumps(window_status()))
        return 0
    if words[0] == "on":
        minutes, level = cfg["minutes_default"], "guests"
        for w in words[1:]:
            if w == "node":
                level = "node"
            elif w.isdigit():
                minutes = int(w)
            else:
                refuse("window", "usage: on [minutes] [node]", " ".join(words))
        print(json.dumps(open_window(minutes, level, by)))
        return 0
    refuse("window", "usage: on [minutes] [node] | off | status", " ".join(words))


ROOT_REFUSE = re.compile(r"\b(zfs|zpool|pvesm)\b")


def root():
    """Forced command on the VM's time-limited root key entry."""
    cmd = os.environ.get("SSH_ORIGINAL_COMMAND", "")
    log("root", f"from {os.environ.get('SSH_CLIENT', '?').split(' ')[0]}: {short(cmd)}")
    if not cmd.strip():
        refuse("root", "no interactive shell")
    w = read_window()
    if not w or w.get("level") != "node":
        refuse("root", "no node window open", cmd)
    cfg = config()
    if ROOT_REFUSE.search(cmd) or any(p in cmd for p in cfg.get("pool_paths", [])):
        refuse("root", "ZFS tools and pool paths are off limits", cmd)
    os.execv("/bin/bash", ["bash", "-c", cmd])


def main():
    role = sys.argv[1] if len(sys.argv) > 1 else ""
    if role == "gate":
        return gate()
    if role == "guest" and os.geteuid() == 0:
        return guest(sys.argv[2:])
    if role == "window" and os.geteuid() == 0:
        return window(sys.argv[2:])
    if role == "root" and os.geteuid() == 0:
        return root()
    sys.exit("usage: claude-gate.py gate|guest|window|root")


if __name__ == "__main__":
    sys.exit(main())
