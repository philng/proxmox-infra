# Claude admin

The Claude admin VM (VMID 190, `claude-admin`) runs Claude Code with a
read-only clone of this repo, reached only through Remote Control (an
outbound connection: nothing listens on it but SSH for your own login). On the node, it gets
no root and no shell. Everything it sends goes through one gate script that
logs it and decides. Writes only work during a **window** that you open
from your phone or Mac, and that closes by itself.

## Setting it up

```sh
scripts/claude-admin-setup.sh                         # everything, asking before each change
scripts/claude-admin-setup.sh --add-unlock-key phone  # your phone's Shortcuts key
```

The script turns the VM on in `.env`, puts Debian's cloud image on the node
(`playbooks/vm-media.yml`), creates the VM on `local-lvm` (`scripts/apply.sh`),
runs `playbooks/claude-admin.yml` inside it, stores the VM's public keys in
Bitwarden, adds its deploy key to GitHub read-only (with the `gh` CLI),
installs the gate and firewall on the node, and walks you through Claude
Code's sign-in. Settings: `inventory/group_vars/all/claude-admin.yml`.

**Manual, once:**

1. In the Bitwarden web app, a machine account `proxmox-infra-claude` with
   access to the `proxmox-infra` project only, and an access token for it
   (the script asks for the token). Bitwarden has no API for this. It stays
   separate from the `proxmox-infra` account that this repo and unifi-infra
   share ([BITWARDEN.md](BITWARDEN.md#one-machine-account-for-both-repos)),
   so a window never reaches UniFi's secrets.
2. A DHCP reservation in UniFi for the VM's MAC, named `claude-admin`
   (`scripts/hosts.sh` lists it). The MAC is made once by tofu and kept in
   its state, not in git.
3. Claude Code's sign-in and Remote Control's first-run questions (the
   script runs them in your terminal).
4. Your phone's Shortcuts (below).

### Inside the VM

| | |
|---|---|
| `claude` account | Claude Code runs here. No sudo, no password, no SSH login |
| Keys | Made in the VM, never copied out: the gate key, the node-window key, the GitHub deploy key (read-only) |
| `~/proxmox-infra` | The clone, plus `.env` copied from yours without any token or secret, your `hosts.yml` and `home.yml`, and the Bitwarden IDs |
| `claude-unlocked CMD` | Runs CMD with what the open window hands out, in memory only. Locked, it stops and says so |
| Managed settings | Web search and fetch allowed; `claude-unlocked` and root on the node ask first (Remote Control shows the question on your phone); `git push`, `gh`, `.env` and `~/.ssh` refused; tofu refused until the state moves to the VM (`claude_admin_tofu: true`) |
| `~/.claude/CLAUDE.md` | Ask before every change, report after, report errors as they happen, stop after two failed fixes, report drift and stop |

Your own login on the VM (your GitHub keys, sudo) is for Ansible and break-glass.

### Unlocking

From the Mac: `scripts/claude-unlock.sh` (60 minutes), `scripts/claude-unlock.sh node`
(root, 20 minutes), `scripts/claude-unlock.sh off`.

From your iPhone, two Shortcuts with the **Run Script Over SSH** action:
host = the node's Tailscale name (or LAN address), user `claude-unlock`,
authentication **SSH Key** (Shortcuts makes it; register its public key with
`--add-unlock-key phone`), script `on 60` for "Unlock Claude" and
`on 20 node` for "Unlock Claude + node". A third with `off` locks it early.
With the node [hardened](TAILSCALE.md#hardening-the-node), add the phone to
`TF_VAR_tailscale_pve_ssh_devices`.

## The node's gate

Installed by `ansible/playbooks/claude-gate.yml` (settings in
`inventory/group_vars/proxmox/claude-gate.yml`); the gate itself is
`ansible/playbooks/files/claude-gate.py`, tested offline by
`scripts/tests/claude_gate_test.py` on every commit.

## What the VM can do

| When | What |
|---|---|
| Always | `pct`/`qm` `list`, `status`, `config` (cloud-init passwords hidden); `status` of the window; `lock` |
| During a window | `pct exec` into the guests in `claude_gate_guests` (101, 102, 103), which is what Ansible runs; `secrets`: a Proxmox API token made for this window (it expires with it), the tofu state passphrase and the Bitwarden tokens tofu and `backup-state.sh` need |
| During a node window | All of the above, plus root over SSH with a key entry sshd stops accepting at the window's end. Commands naming `zfs`, `zpool`, `pvesm` or a pool path are still refused |
| Never | The fileserver (100), any container with a host bind mount, `pct set`, `qm set`, `pveum`, `pvesm`, `zfs`, `zpool`, an interactive shell, anything not listed above |

Every command, allowed or refused, is logged: `journalctl -t claude-gate`.

## Windows

Your phone and Mac each have a key on the `claude-unlock` account that can
only run the window helper:

| Command (over SSH as `claude-unlock`) | Does |
|---|---|
| `on` | Opens a guests-and-tofu window for 60 minutes (`claude_gate_minutes_default`) |
| `on 120` | ...for 120 minutes (at most `claude_gate_minutes_max`, 240) |
| `on 20 node` | A node-level window, root included (at most `claude_gate_node_minutes_max`, 30) |
| `off` | Closes it now (the VM can also always close it, never open it) |
| `status` | Open or not, which level, minutes left |

A window lives in `/run/claude-gate` (memory), so a reboot closes it. A
timer closes it on time, and every command checks the time too. Closing it
deletes the window's API token and root key entry.

The Proxmox token a window makes belongs to `tofu@pve` with the role in
`claude_gate_tofu_role` (`TofuGuests`, from `scripts/token-role.sh guests`).

## Keys and secrets (Bitwarden, never git)

| Key | What |
|---|---|
| `claude/node-public-key` | The VM's key for the `claude` account (only from `CLAUDE_ADMIN_ADDRESS` in `.env`) |
| `claude/root-window-public-key` | The VM's separate key for node windows |
| `claude/unlock-keys` | One line per device: `<name> <public key>`, e.g. `phone ssh-ed25519 AAAA...` |
| `claude/window-bws-token` | The Bitwarden token a window hands out, for tofu |
| `claude/window-drive-backup-token` | The drive-backup login a window hands out, for `backup-state.sh` |

After changing any of them: `ansible-playbook playbooks/claude-gate.yml`
(after a tofu run, which refreshes the IDs Ansible reads).

## Turning it off

Remove the keys from Bitwarden and re-run the playbook (the accounts then
accept no key), or on the node: `claude-window off` and delete
`/var/lib/claude/.ssh/authorized_keys`. Delete the `proxmox-infra-claude`
machine account's token in Bitwarden and the deploy key on GitHub. The VM
itself has `prevent_destroy`, like every guest, so removing it is a change
to the repo, not a setting.
