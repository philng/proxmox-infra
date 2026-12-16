# Claude admin: the node's gate

The Claude admin VM (being built; this page grows with it) runs Claude Code
with this repo, reached only through Remote Control. On the node, it gets
no root and no shell. Everything it sends goes through one gate script that
logs it and decides. Writes only work during a **window** that you open
from your phone or Mac, and that closes by itself.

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
`/var/lib/claude/.ssh/authorized_keys`.
