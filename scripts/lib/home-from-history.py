"""Rebuild ansible/inventory/group_vars/all/home.yml from this repo's git
history, once: before home.yml existed, the addresses lived in lan.yml and
firewall.yml and the MACs in tofu/*.tf and fedora.yml. Prints the file to
stdout, or exits 1 if history doesn't have them. Run by setup-bitwarden.sh.
"""
import re
import subprocess
import sys

repo = sys.argv[1]
LAN = "ansible/inventory/group_vars/all/lan.yml"


def git(*args):
    return subprocess.run(["git", "-C", repo, *args], capture_output=True, text=True).stdout


# The newest commit whose lan.yml still had lan_gateway: HEAD, or the
# parent of the commit that took it out.
if "lan_gateway:" in git("show", f"HEAD:{LAN}"):
    old = "HEAD"
else:
    commit = git("log", "-n1", "--format=%H", "-G", "^lan_gateway:", "--", LAN).strip()
    if not commit:
        sys.exit(1)
    old = commit + "^"
show = lambda path: git("show", f"{old}:{path}")

lan = show(LAN)
gateway = re.search(r"(?m)^lan_gateway:\s*(\S+)", lan)
cidrs = re.search(r"(?m)^home_lan_cidrs:\s*\n((?:\s+-\s*\S+\n?)+)", lan)
if not gateway or not cidrs:
    sys.exit(1)

macs = {}
for tf in ("tofu/guests.tf", "tofu/tandoor.tf", "tofu/workout.tf"):
    for m in re.finditer(r'mac_address\s*=\s*"([0-9A-Fa-f:]{17})"[\s\S]*?guest_vlans,\s*"([a-z-]+)"', show(tf)):
        macs[m.group(2)] = m.group(1).upper()
fed = re.search(r'(?m)^fedora_mac:\s*"?([0-9A-Fa-f:]{17})', show("ansible/inventory/group_vars/all/fedora.yml"))
if fed:
    macs["fedora"] = fed.group(1).upper()
peer = re.search(r'(?ms)^  haos:.*?out:\s*\["([0-9.]+)"\]', show("ansible/inventory/group_vars/all/firewall.yml"))

out = ["# Your addresses and the guests' MACs (home.yml.example explains each).",
       "# Rebuilt from the repo's history by scripts/setup-bitwarden.sh; a copy is in",
       "# Bitwarden as home/settings.",
       f"lan_gateway: {gateway.group(1)}",
       "home_lan_cidrs:"]
out += ["  - " + c.strip().lstrip("-").strip() for c in cidrs.group(1).strip().splitlines()]
out.append("guest_macs:")
out += [f'  {k}: "{v}"' for k, v in sorted(macs.items())]
out.append(f'haos_lan_peers: [{chr(34) + peer.group(1) + chr(34) if peer else ""}]')
print("\n".join(out))
