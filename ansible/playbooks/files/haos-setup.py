#!/usr/bin/env python3
"""Onboard Home Assistant and keep its users in step with the repo.

Run by playbooks/haos.yml on the computer running Ansible when it has a URL
for Home Assistant (the node can't reach the IoT VLAN), else on the Proxmox
node, which finds the address through the guest agent. Standard library only.

Settings come as base64 JSON in HAOS_SETTINGS_B64, secrets as environment variables
(never arguments, so they don't show up in `ps`). Prints one JSON line:
{"changed": bool, "actions": [...]}; the actions never contain secrets.

Safe to re-run: every step checks first and only changes what differs.
"""

import base64
import json
import os
import socket
import struct
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

S = json.loads(base64.b64decode(os.environ["HAOS_SETTINGS_B64"]))
OWNER_PASSWORD = os.environ.get("HAOS_OWNER_PASSWORD", "")
API_TOKEN = os.environ.get("HAOS_API_TOKEN", "")
HOME_LOCATION = os.environ.get("HAOS_HOME_LOCATION", "")
USER_PASSWORDS = json.loads(base64.b64decode(os.environ.get("HAOS_USER_PASSWORDS_B64") or "e30="))
SET_PASSWORDS = S.get("set_passwords", False)
CHECK = S.get("check", False)

actions = []


def fail(msg):
    print(json.dumps({"failed": True, "msg": msg, "actions": actions}))
    sys.exit(1)


def act(what):
    actions.append(("would " if CHECK else "") + what)


# --- Finding Home Assistant -------------------------------------------------


def guest_ipv4(vmid):
    """The VM's LAN address, from the QEMU guest agent HAOS ships."""
    out = subprocess.run(
        ["qm", "guest", "cmd", str(vmid), "network-get-interfaces"],
        capture_output=True,
        text=True,
        check=False,
    )
    if out.returncode != 0:
        return None
    for iface in json.loads(out.stdout):
        if iface.get("name") == "lo":
            continue
        for addr in iface.get("ip-addresses", []):
            ip = addr.get("ip-address", "")
            if addr.get("ip-address-type") != "ipv4" or ip.startswith(("127.", "172.30.", "172.17.")):
                continue  # skip loopback and HAOS's internal Docker networks
            return ip
    return None


def ip_for_vm():
    deadline = time.time() + S.get("wait_seconds", 900)
    while time.time() < deadline:
        ip = guest_ipv4(S["vmid"])
        if ip:
            return ip
        time.sleep(10)
    fail(f"VM {S['vmid']} reported no LAN address through the guest agent. Is it running?")


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None  # hand 3xx back to the caller instead of following it


_OPENER = urllib.request.build_opener(_NoRedirect)


LAST_ERROR = {}  # base URL -> why the last probe there didn't work


def is_home_assistant(base):
    """True if Home Assistant's own sign-in API answers at base."""
    try:
        with _OPENER.open(base + "/auth/providers", timeout=10) as resp:
            body = json.loads(resp.read() or b"null")
    except (urllib.error.URLError, OSError, ValueError):
        return False
    providers = body.get("providers") if isinstance(body, dict) else body
    return isinstance(providers, list) and any(isinstance(p, dict) and "type" in p for p in providers)


def probe(base):
    """(onboarding steps, None) if Home Assistant itself answers at base,
    else (None, a redirect target or None)."""
    try:
        with _OPENER.open(base + "/api/onboarding", timeout=10) as resp:
            raw = resp.read()
            try:
                body = json.loads(raw or b"null")
            except ValueError:
                LAST_ERROR[base] = f"HTTP {resp.status}, not JSON: {raw[:80]!r}"
                return None, None
            if isinstance(body, list):
                return {st["step"]: st["done"] for st in body}, None
            LAST_ERROR[base] = f"HTTP {resp.status}, not the onboarding list: {raw[:80]!r}"
    except urllib.error.HTTPError as err:
        LAST_ERROR[base] = f"HTTP {err.code}"
        # Newer Home Assistant drops /api/onboarding once onboarding is done.
        # Make sure it's Home Assistant (its sign-in page lists providers)
        # rather than HAOS's "preparing" page, then treat every step as done.
        if err.code == 404 and is_home_assistant(base):
            return {step: True for step in ("user", "core_config", "analytics", "integration")}, None
        # New installs serve Home Assistant on port 80 and redirect 8123 to it
        # until onboarding is done (HA 2026.12). HAOS's "preparing" page also
        # sits on 80 and answers /api/ with 401 until Home Assistant is up.
        if err.code in (301, 302, 307, 308) and err.headers.get("Location"):
            loc = urllib.parse.urlparse(urllib.parse.urljoin(base + "/", err.headers["Location"]))
            return None, f"{loc.scheme}://{loc.netloc}"
    except (urllib.error.URLError, OSError, ValueError) as err:
        LAST_ERROR[base] = str(getattr(err, "reason", None) or err)
    return None, None


def find_home_assistant():
    """Wait until Home Assistant answers. Returns (base URL, onboarding steps)."""
    if S.get("url"):
        base = S["url"].rstrip("/")
        candidates = [base]
        if urllib.parse.urlparse(base).port is None:
            candidates.append(base + ":8123")  # older installs only listen on 8123
    else:
        ip = ip_for_vm()
        candidates = [f"http://{ip}", f"http://{ip}:8123"]
    deadline = time.time() + S.get("wait_seconds", 900)
    while time.time() < deadline:
        for base in candidates:
            steps, target = probe(base)
            if steps is None and target:
                base = target
                steps, _ = probe(base)
            if steps is not None:
                return base, steps
        time.sleep(10)
    why = "; ".join(f"{b}: {LAST_ERROR[b]}" for b in candidates if b in LAST_ERROR)
    fail(
        f"Home Assistant didn't answer at {' or '.join(candidates)}"
        + (f" ({why})" if why else "")
        + f", tried from {socket.gethostname()}. A first boot can take 20 minutes; run it again."
    )


BASE, STEPS = find_home_assistant()
CLIENT_ID = BASE + "/"
REDIRECT_URI = BASE + "/?auth_callback=1"


# --- HTTP -------------------------------------------------------------------


def http(method, path, body=None, token=None, form=False):
    data = None
    headers = {}
    if body is not None:
        if form:
            data = urllib.parse.urlencode(body).encode()
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        else:
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
    if token:
        headers["Authorization"] = "Bearer " + token
    req = urllib.request.Request(BASE + path, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read()
            return resp.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as err:
        raw = err.read()
        try:
            return err.code, json.loads(raw)
        except ValueError:
            return err.code, raw.decode(errors="replace")


def token_from_code(code):
    status, body = http(
        "POST",
        "/auth/token",
        {"grant_type": "authorization_code", "code": code, "client_id": CLIENT_ID},
        form=True,
    )
    if status != 200 or not isinstance(body, dict) or "access_token" not in body:
        fail(f"Couldn't swap the auth code for a token (HTTP {status}).")
    return body["access_token"]


def login(username, password):
    """Log in like the web UI does. Returns an access token, or None."""
    status, flow = http(
        "POST",
        "/auth/login_flow",
        {"client_id": CLIENT_ID, "handler": ["homeassistant", None], "redirect_uri": REDIRECT_URI},
    )
    if status != 200 or not isinstance(flow, dict) or "flow_id" not in flow:
        return None
    status, result = http(
        "POST",
        f"/auth/login_flow/{flow['flow_id']}",
        {"client_id": CLIENT_ID, "username": username, "password": password},
    )
    if status != 200 or not isinstance(result, dict) or result.get("type") != "create_entry":
        return None
    return token_from_code(result["result"])


# --- WebSocket (users, core config and analytics only have WebSocket APIs) ---


class WS:
    def __init__(self, token):
        url = urllib.parse.urlparse(BASE)
        self.sock = socket.create_connection((url.hostname, url.port or 80), timeout=60)
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall(
            (
                f"GET /api/websocket HTTP/1.1\r\nHost: {url.netloc}\r\n"
                "Upgrade: websocket\r\nConnection: Upgrade\r\n"
                f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n"
            ).encode()
        )
        head = b""
        while b"\r\n\r\n" not in head:
            chunk = self.sock.recv(4096)
            if not chunk:
                fail("WebSocket handshake failed.")
            head += chunk
        if b" 101 " not in head.split(b"\r\n", 1)[0]:
            fail("WebSocket handshake refused.")
        self.buf = head.split(b"\r\n\r\n", 1)[1]
        self.next_id = 1
        if self.recv().get("type") != "auth_required":
            fail("Unexpected WebSocket greeting.")
        self.send({"type": "auth", "access_token": token})
        if self.recv().get("type") != "auth_ok":
            fail("Home Assistant refused the token on the WebSocket API.")

    def _read(self, n):
        while len(self.buf) < n:
            chunk = self.sock.recv(65536)
            if not chunk:
                fail("WebSocket closed.")
            self.buf += chunk
        out, self.buf = self.buf[:n], self.buf[n:]
        return out

    def send(self, obj):
        payload = json.dumps(obj).encode()
        n = len(payload)
        if n < 126:
            header = struct.pack("!BB", 0x81, 0x80 | n)
        elif n < 65536:
            header = struct.pack("!BBH", 0x81, 0x80 | 126, n)
        else:
            header = struct.pack("!BBQ", 0x81, 0x80 | 127, n)
        mask = os.urandom(4)
        masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
        self.sock.sendall(header + mask + masked)

    def recv(self):
        message = b""
        while True:
            b1, b2 = self._read(2)
            n = b2 & 0x7F
            if n == 126:
                n = struct.unpack("!H", self._read(2))[0]
            elif n == 127:
                n = struct.unpack("!Q", self._read(8))[0]
            data = self._read(n)
            opcode = b1 & 0x0F
            if opcode == 0x8:
                fail("WebSocket closed by Home Assistant.")
            if opcode == 0x9:  # ping: answer and keep reading
                continue
            message += data
            if b1 & 0x80:
                return json.loads(message)

    def call(self, msg_type, optional=False, **fields):
        msg_id = self.next_id
        self.next_id += 1
        self.send({"id": msg_id, "type": msg_type, **fields})
        while True:
            reply = self.recv()
            if reply.get("id") == msg_id and reply.get("type") == "result":
                if not reply.get("success"):
                    if optional:
                        return None
                    err = reply.get("error", {})
                    fail(f"{msg_type} failed: {err.get('message', err)}")
                return reply.get("result")


# --- Steps ------------------------------------------------------------------


def onboard_owner(steps):
    """The first account. Returns a token for the owner."""
    owner = S["owner"]
    if not steps.get("user"):
        if not OWNER_PASSWORD:
            fail("haos/owner-password isn't in Bitwarden yet. Run scripts/apply.sh first.")
        act(f"create the owner account {owner['username']}")
        if CHECK:
            return None
        status, body = http(
            "POST",
            "/api/onboarding/users",
            {
                "client_id": CLIENT_ID,
                "name": owner["name"],
                "username": owner["username"],
                "password": OWNER_PASSWORD,
                "language": S["core"]["language"],
            },
        )
        if status != 200 or not isinstance(body, dict) or "auth_code" not in body:
            fail(f"Creating the owner account failed (HTTP {status}: {body}).")
        return token_from_code(body["auth_code"])

    token = login(owner["username"], OWNER_PASSWORD) if OWNER_PASSWORD else None
    if token:
        return token
    if API_TOKEN:
        return API_TOKEN
    fail(
        f"Home Assistant already has an owner, and logging in as {owner['username']} with "
        "haos/owner-password from Bitwarden didn't work (made by hand with another name or "
        "password?). Fix: in Home Assistant open your profile > Security > Long-lived access "
        "tokens, create one, then run scripts/setup-bitwarden.sh and paste it for "
        "haos/api-token. Then re-run this playbook."
    )


def parse_location():
    if not HOME_LOCATION:
        return {}
    parts = [p.strip() for p in HOME_LOCATION.split(",")]
    try:
        loc = {"latitude": float(parts[0]), "longitude": float(parts[1])}
        if len(parts) > 2 and parts[2]:
            loc["elevation"] = int(float(parts[2]))
    except (ValueError, IndexError):
        fail("haos/home-location in Bitwarden should look like 47.61,-122.33 or 47.61,-122.33,50.")
    return loc


def core_config(ws, steps):
    wanted = dict(S["core"])
    wanted.update(parse_location())
    current = ws.call("get_config")
    if not steps.get("core_config") and "latitude" not in wanted:
        # First onboarding without a saved location: use Home Assistant's own
        # guess from this network's public IP, like its web UI does.
        detected = ws.call("config/core/detect", optional=True) or {}
        for k in ("latitude", "longitude", "elevation"):
            if detected.get(k) is not None:
                wanted[k] = detected[k]
    unit_now = current.get("unit_system", {})
    unit_now = "metric" if unit_now.get("temperature") == "°C" else "us_customary"
    diff = {}
    for k, v in wanted.items():
        now = unit_now if k == "unit_system" else current.get(k)
        if now != v:
            diff[k] = v
    if diff:
        act("set " + ", ".join(sorted(diff)))
        if not CHECK:
            ws.call("config/core/update", **diff)
    if not steps.get("core_config"):
        act("finish onboarding: location and units")
        if not CHECK:
            http("POST", "/api/onboarding/core_config", {}, token=ws.token)


def analytics(ws, steps):
    info = ws.call("analytics", optional=True) or {}
    prefs = info.get("preferences") or {}
    on = sorted(k for k, v in prefs.items() if v)
    if on:
        act("turn analytics off (" + ", ".join(on) + ")")
        if not CHECK:
            ws.call("analytics/preferences", preferences={k: False for k in prefs})
    if not steps.get("analytics"):
        act("finish onboarding: analytics (off)")
        if not CHECK:
            http("POST", "/api/onboarding/analytics", {}, token=ws.token)


def integration(ws, steps):
    if not steps.get("integration"):
        act("finish onboarding")
        if not CHECK:
            http(
                "POST",
                "/api/onboarding/integration",
                {"client_id": CLIENT_ID, "redirect_uri": REDIRECT_URI},
                token=ws.token,
            )


def users(ws):
    listed = ws.call("config/auth/list")
    by_name = {u["username"]: u for u in listed if u.get("username")}
    owner = by_name.get(S["owner"]["username"])

    if SET_PASSWORDS and owner and OWNER_PASSWORD:
        act(f"set {owner['username']}'s password from Bitwarden")
        if not CHECK:
            ws.call("config/auth_provider/homeassistant/admin_change_password", user_id=owner["id"], password=OWNER_PASSWORD)

    for u in S["users"]:
        groups = ["system-admin"] if u.get("admin") else ["system-users"]
        local_only = bool(u.get("local_only", False))
        password = USER_PASSWORDS.get(u["username"], "")
        have = by_name.get(u["username"])
        if not have:
            if not password:
                fail(f"No Bitwarden password for {u['username']} yet. Run scripts/apply.sh first.")
            act(f"create user {u['username']}")
            if CHECK:
                continue
            made = ws.call("config/auth/create", name=u["name"], group_ids=groups, local_only=local_only)
            ws.call(
                "config/auth_provider/homeassistant/create",
                user_id=made["user"]["id"],
                username=u["username"],
                password=password,
            )
            continue
        if have.get("is_owner"):
            continue  # the owner's rights aren't changed from here
        update = {}
        if have.get("name") != u["name"]:
            update["name"] = u["name"]
        if sorted(have.get("group_ids", [])) != groups:
            update["group_ids"] = groups
        if bool(have.get("local_only")) != local_only:
            update["local_only"] = local_only
        if not have.get("is_active", True):
            update["is_active"] = True
        if update:
            act(f"update user {u['username']} (" + ", ".join(sorted(update)) + ")")
            if not CHECK:
                ws.call("config/auth/update", user_id=have["id"], **update)
        if SET_PASSWORDS and password:
            act(f"set {u['username']}'s password from Bitwarden")
            if not CHECK:
                ws.call("config/auth_provider/homeassistant/admin_change_password", user_id=have["id"], password=password)

    for name in S["users_absent"]:
        have = by_name.get(name)
        if have and not have.get("is_owner"):
            act(f"delete user {name}")
            if not CHECK:
                ws.call("config/auth/delete", user_id=have["id"])


def main():
    steps = STEPS
    token = onboard_owner(steps)
    if token is None:  # check mode before the owner exists: nothing to log in with
        for step in ("core_config", "analytics", "integration"):
            if not steps.get(step):
                act(f"finish onboarding step {step}")
        for u in S["users"]:
            act(f"create user {u['username']}")
    else:
        ws = WS(token)
        ws.token = token
        core_config(ws, steps)
        analytics(ws, steps)
        integration(ws, steps)
        users(ws)
    print(json.dumps({"changed": bool(actions) and not CHECK, "actions": actions, "url": BASE}))


main()
