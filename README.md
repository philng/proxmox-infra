# proxmox-infra

Infrastructure for my Proxmox homelab: the node and its guests
(fileserver, AdGuard, Home Assistant OS; Fedora server on hold). The goal is to
rebuild an almost identical setup with minimal manual work: see
[Rebuilding from scratch](#rebuilding-from-scratch). App config for the Fedora server lives
in its own repo; this repo only owns the *machine*.

```
tofu/      VM/LXC definitions (OpenTofu + bpg/proxmox provider)
ansible/   Proxmox host baseline and guest-level basics
```

**Storage is off limits.** This repo never creates, changes or destroys ZFS
pools, datasets, disks or Proxmox storage entries. See
[docs/SAFETY.md](docs/SAFETY.md) for the guardrails and the pre-apply routine.

```
scripts/   setup, safety checks (plan check, pre-apply ZFS snapshot, guards)
dns/       hosts.json: names, IPs and MACs for UniFi (scripts/hosts.sh)
docs/      SAFETY.md, APP-CONFIG.md (Samba, NFS, AdGuard configs), USERS.md (your login)
```

## Tools

Every tool this repo needs (OpenTofu, jq, the `bws` CLI, Python, Ansible,
pre-commit and the Ansible collections) is pinned in `mise.toml` and
installed per repo, so nothing on your system changes. One command sets it
all up on macOS or Linux, and is safe to re-run:

```sh
scripts/bootstrap.sh
```

It installs [mise](https://mise.jdx.dev) if needed (Homebrew on macOS,
otherwise into `~/.local/bin`), the pinned tools, Ansible and pre-commit into
`.venv/` and collections into `.ansible/`, the git hooks, a `.env` from
`.env.example`, and adds the mise hook to your shell rc once so the tools are
on PATH only inside this repo. `--no-shell-hook` skips the rc edit (then
prefix commands with `mise exec --`). `mise run doctor` shows the versions.

To remove it all: delete `.venv/` and `.ansible/`, and run `mise prune`.

## One-time setup

Works over the LAN; the node doesn't need to be on Tailscale yet.

1. **By hand, in the Bitwarden web app:** turn on Secrets Manager and create
   a machine account with an access token
   ([docs/BITWARDEN.md](docs/BITWARDEN.md#one-time-setup), about 5 minutes).
   Bitwarden has no API for this part.
2. **Everything else:**
   ```sh
   scripts/bootstrap.sh
   ```
   It installs the tools ([Tools](#tools)) and the pre-commit hooks, then
   asks for the Bitwarden token and the node's address. Give its **LAN IP**
   until it has joined Tailscale. The address is checked against the
   Proxmox API (a self-signed certificate is detected and allowed) and saved
   to `.env` and `ansible/inventory/hosts.yml`. It then creates the project
   and the state passphrase, creates the read-only Proxmox API token on the
   node over SSH and stores it, and asks for the Tailscale OAuth client
   (Enter skips; tofu leaves Tailscale alone until it's there). The token can
   only read; swap it for the narrow `TofuGuests` role
   (`scripts/token-role.sh guests`, see [docs/SAFETY.md](docs/SAFETY.md#api-token))
   once you want tofu to manage guests.
3. `source scripts/load-secrets.sh`. The scripts run `tofu init` on their
   own the first time (and after a provider change); commit the
   `tofu/.terraform.lock.hcl` it creates. `scripts/tofu-init.sh --force`
   re-runs it by hand.

### First run, in order

```sh
scripts/bootstrap.sh                          # LAN IP when asked
scripts/doctor.sh                             # read-only check of everything, with fixes
scripts/adopt-guests.sh adguard fileserver    # import, state only
# Tailscale: add tag:homelab, then an OAuth trust credential (docs/TAILSCALE.md)
scripts/setup-bitwarden.sh                    # stores it
source scripts/load-secrets.sh && scripts/apply.sh   # policy, MagicDNS, auth key
(cd ansible && VIA_LAN=1 ansible-playbook playbooks/tailscale.yml)   # join over LAN
scripts/setup-bitwarden.sh --node pve.<tailnet>.ts.net   # switch .env to Tailscale
```

Until that last step everything goes over the LAN; Ansible needs
`VIA_LAN=1` until the node has joined.

`scripts/doctor.sh` checks tools, `.env`, Bitwarden, the Proxmox API and
token role, the node name, SSH, tofu's lock file, Tailscale and Ansible
reachability, and prints the fix for anything that fails. It changes
nothing. `adopt-guests.sh` and `apply.sh` run its tofu checks first, and
they load the Bitwarden secrets themselves.

## Getting in

**Tailscale first** ([docs/TAILSCALE.md](docs/TAILSCALE.md)): you, Ansible
and tofu all use the tailnet names. **LAN SSH with your GitHub keys** is the
fallback (`VIA_LAN=1` for Ansible). Who can reach what is in
[docs/NETWORK.md](docs/NETWORK.md): the tailnet policy is managed in code
(`tofu/tailscale.tf`), and the homelab can never connect out to your devices.

## Adopting the existing guests

One command per batch of guests, using the names they have in Proxmox:

```sh
source scripts/load-secrets.sh
scripts/adopt-guests.sh adguard fileserver   # add fedora when you're ready
```

It looks up the VMIDs through the API, generates the resource code into
`tofu/guests.tf` with the guards already in, runs the guarded plan targeted
at those guests, and asks before applying. Applying an import only writes
state; the read-only token is enough. If the plan isn't clean, fix
`tofu/guests.tf` and run the same command again. Commit `guests.tf` at the
end. Use `tofuname=proxmoxname` if a guest's Proxmox name differs.

The key rules (the script enforces both):
- every guest gets the lifecycle guards from `tofu/guests.tf.example`
- **never apply until `scripts/check-plan.sh` passes and the plan shows no
  changes to the existing guests.**

## Everyday use

```sh
source scripts/load-secrets.sh              # Bitwarden -> env
scripts/apply.sh                            # plan check, ZFS snapshot, confirm, apply

cd ansible
ansible-playbook playbooks/proxmox-host.yml                 # repos, baseline
ansible-playbook playbooks/proxmox-host.yml --tags updates  # package upgrades
ansible-playbook playbooks/rotate-credentials.yml           # on demand only
ansible-playbook playbooks/tailscale.yml                    # join the tailnet
```

## App configs (Samba, NFS, AdGuard)

The fileserver is configured from this repo only: shares in
`ansible/files/apps/fileserver/smb.conf`, NFS in `exports`, Samba users in
`ansible/inventory/host_vars/fileserver/samba.yml` with passwords in
Bitwarden. AdGuard's settings live in `ansible/files/apps/adguard/` with
its login in Bitwarden; the dashboard is for logs and stats. Edit, preview,
push:

```sh
cd ansible
VIA_LAN=1 ansible-playbook playbooks/app-config-pull.yml        # first time only: seeds the repo
VIA_LAN=1 ansible-playbook playbooks/app-config.yml --check --diff
VIA_LAN=1 ansible-playbook playbooks/app-config.yml --diff      # validate, push, reload
```

See [docs/APP-CONFIG.md](docs/APP-CONFIG.md).

Your own login (`philng`) goes on the host and every guest with
`playbooks/users.yml`: sudo, your GitHub SSH keys, its password in
Bitwarden, and a Proxmox web UI login. See [docs/USERS.md](docs/USERS.md).

The host baseline also enforces break-glass SSH: an exact list of root keys
from `ansible/inventory/group_vars/proxmox/ssh.yml`, with key-only sshd on
the LAN. See [docs/BITWARDEN.md](docs/BITWARDEN.md#break-glass-ssh).

Package upgrades only run with `--tags updates`, because they bring new
kernels and ZFS modules. Snapshot first and reboot afterwards.

## Home Assistant OS

Defined in `tofu/haos.tf` (q35, UEFI, 2 cores, 4 GB RAM, 32 GB disk on
`local-zfs`). It's off until you turn it on, so no apply creates it by
surprise. Proxmox can't unpack the `.xz` image itself, so:

```sh
cd ansible && ansible-playbook playbooks/haos-image.yml   # image -> local:iso
cd .. && scripts/token-role.sh guests                     # the read-only token can't create VMs
scripts/env-set.sh TF_VAR_haos_enabled true                # idempotent
scripts/apply.sh
```

This needs the `TofuGuests` token, not the read-only one
(`scripts/token-role.sh guests`). The disk import
runs over the provider's root SSH connection to the node. The image version
lives in `ansible/inventory/group_vars/proxmox/haos.yml` and only matters for
the first boot: HAOS updates itself afterwards.

## Rebuilding from scratch

The goal: recreate an almost identical setup on a fresh Proxmox install with
as little manual work as possible. Every script here is safe to re-run, and
settings go in through scripts (`scripts/setup-bitwarden.sh`,
`scripts/env-set.sh`), not hand edits.

**Unavoidable manual steps**
1. Install Proxmox VE, and set the node name and the LAN address.
2. Recreate the ZFS pools, or import them from the old disks. This repo never
   touches storage ([docs/SAFETY.md](docs/SAFETY.md)).
3. Turn on Secrets Manager and create the machine account token in the
   Bitwarden web app, once ([docs/BITWARDEN.md](docs/BITWARDEN.md#one-time-setup)).
4. Create the Tailscale OAuth credential in the admin console, once
   ([docs/TAILSCALE.md](docs/TAILSCALE.md)).

**Then, in order**
```sh
scripts/bootstrap.sh                 # tools, .env, Bitwarden, API token, Tailscale login
scripts/doctor.sh                    # read-only check, prints fixes
scripts/token-role.sh guests         # let tofu create guests (no storage rights)
cd ansible
VIA_LAN=1 ansible-playbook playbooks/lxc-template.yml   # Debian template for the containers
cd ..
scripts/apply.sh                     # secrets, tailnet policy, MagicDNS, creates fileserver + adguard
cd ansible
VIA_LAN=1 ansible-playbook playbooks/proxmox-host.yml   # repos, root keys, key-only SSH
VIA_LAN=1 ansible-playbook playbooks/lxc-guests.yml     # bind mounts, Samba/NFS, AdGuard Home
VIA_LAN=1 ansible-playbook playbooks/users.yml          # your login everywhere
VIA_LAN=1 ansible-playbook playbooks/tailscale.yml      # join the tailnet
VIA_LAN=1 ansible-playbook playbooks/firewall.yml
VIA_LAN=1 ansible-playbook playbooks/app-config.yml     # Samba, NFS, AdGuard configs
```

How the containers get built: `tofu/guests.tf` creates fileserver (CT 100)
and adguard (CT 101) from the Debian template that `lxc-template.yml`
downloads, with the same IDs, MACs, IPs, sizes and network. Then
`lxc-guests.yml` does what only root can: the fileserver's bind mounts of
the data folders (`ansible/inventory/host_vars/fileserver/lxc.yml`), plus
Python, Samba (NFS if `exports` lists shares) and AdGuard Home. Finally
`app-config.yml` writes their settings. On a fresh install it sets up the
Samba users and AdGuard's login from Bitwarden. Differences from the
originals: Debian 13 instead of whatever they were built from, and adguard
without `keyctl`, which only root can set and AdGuard doesn't need.

**Checking that the live containers are left alone** (both read-only):
```sh
scripts/check-plan.sh                                   # expect no changes to the guests
cd ansible && VIA_LAN=1 ansible-playbook playbooks/lxc-guests.yml --check --diff
```
The first should list no `proxmox_virtual_environment_container` changes.
The second should report nothing changed for fileserver and adguard. It
also writes `host_vars/<guest>/lxc_idmap.yml` if a container has a custom
ID mapping, so a rebuild gets the same one (commit it).

**Captured in the repo:** the node's apt repos, SSH and firewall rules; your
login and SSH keys on every machine; every password and key (made by tofu,
kept in Bitwarden); the Tailscale policy, MagicDNS and auth key; the
guest definitions (`tofu/guests.tf`), their OS template, bind mounts and
the packages inside (Samba, NFS, AdGuard Home); the Samba, NFS and AdGuard configs and
Samba users; local DNS names (`dns/hosts.json`); the HAOS VM definition.

**Not captured yet:**
- **ZFS pools and the data on them.** Restore them from your own backups.
- **The node's network config** (bridges, VLANs). Done by hand with console
  access ([docs/NETWORK.md](docs/NETWORK.md)).
- **Home Assistant's own setup.** The VM is defined, but restore Home
  Assistant from one of its own backups.
- **hermesagent and fedora.** Both are on hold and not managed here.
- **UniFi.** Its DHCP reservations and DNS records are entered by hand from
  `dns/hosts.json`.

## Not in Git

`.env` (only the Bitwarden access token), `*.tfstate`, `ansible/inventory/hosts.yml`,
and the generated `ansible/inventory/group_vars/all/bitwarden_ids.yml`.
State is always encrypted, with the passphrase kept in Bitwarden. Still keep
a copy of the state file somewhere off the node.
