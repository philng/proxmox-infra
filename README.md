# proxmox-infra

Infrastructure for my Proxmox homelab: the node and its guests
(fileserver, AdGuard, Tandoor Recipes, a Speediance workout coach, Home Assistant OS, a Fedora CoreOS VM). The goal is to
rebuild an almost identical setup with minimal manual work: see
[Rebuilding from scratch](#rebuilding-from-scratch). App config for the Fedora CoreOS VM lives
in its own repo ([machine-setup](https://github.com/philng/machine-setup)); this
repo builds the *machine* and runs machine-setup in it.

```
tofu/      VM/LXC definitions (OpenTofu + bpg/proxmox provider)
ansible/   Proxmox host baseline and guest-level basics
```

**Storage is off limits.** This repo never creates, changes or destroys ZFS
pools, datasets, disks or Proxmox storage entries. See
[docs/SAFETY.md](docs/SAFETY.md) for the guardrails.

```
scripts/   setup, safety checks (plan check, guards)
dns/       hosts.json: names, IPs and MACs for UniFi (scripts/hosts.sh)
docs/      SAFETY.md, TESTING.md (CI, dry runs, test guests), APP-CONFIG.md (Samba, AdGuard configs), USERS.md (your login), TANDOOR.md, WORKOUT.md, BACKUPS.md (Google Drive)
```

## Tools

Every tool this repo needs (OpenTofu, jq, the `bw` CLI, Python, Ansible,
pre-commit and the Ansible collections) is pinned in `mise.toml` and
installed per repo, so nothing on your system changes. Two of Philip's own
tools, [bws-kit](https://github.com/philng/bws-kit) (Bitwarden Secrets
Manager, with the `bws` CLI) and
[drive-backup](https://github.com/philng/drive-backup) (encrypted backups to
Google Drive, with rclone), go into `~/.local/bin` at the versions and
checksums pinned in `ansible/inventory/group_vars/all/tools.yml`. One command sets it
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
nothing. `apply.sh` runs its tofu checks first, and loads the Bitwarden
secrets itself.

## Getting in

**Tailscale first** ([docs/TAILSCALE.md](docs/TAILSCALE.md)): you, Ansible
and tofu all use the tailnet names. **LAN SSH with your GitHub keys** is the
fallback (`VIA_LAN=1` for Ansible). Who can reach what is in
[docs/NETWORK.md](docs/NETWORK.md): the tailnet policy is managed in code
(`tofu/tailscale.tf`), and the homelab can never connect out to your devices.

## Everyday use

Preview first, apply second ([docs/TESTING.md](docs/TESTING.md)):

```sh
source scripts/load-secrets.sh              # Bitwarden -> env
scripts/dry-run.sh                          # tofu plan + playbooks --check, changes nothing
scripts/apply.sh                            # plan check, confirm, apply

cd ansible
ansible-playbook playbooks/proxmox-host.yml                 # repos, baseline
ansible-playbook playbooks/updates.yml --check              # what would update
ansible-playbook playbooks/updates.yml                      # host, containers, AdGuard, template
ansible-playbook playbooks/rotate-credentials.yml           # on demand only
ansible-playbook playbooks/tailscale.yml                    # join the tailnet
```

## App configs (Samba, AdGuard)

The fileserver is configured from this repo only: shares in
`ansible/files/apps/fileserver/smb.conf`, Samba users in
`ansible/inventory/host_vars/fileserver/samba.yml` with passwords in
Bitwarden. AdGuard's settings live in `ansible/files/apps/adguard/` with
its login in Bitwarden; the dashboard is for logs and stats. Edit, preview,
push:

```sh
cd ansible
VIA_LAN=1 ansible-playbook playbooks/app-config-pull.yml        # copy live changes (e.g. from AdGuard's dashboard) into the repo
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

Security updates install on their own every day on the host and the
containers. Everything else (all packages, AdGuard Home, the container
template) updates when you run `playbooks/updates.yml`, which never
reboots and lists what needs one. See [docs/UPDATES.md](docs/UPDATES.md).

## Tandoor Recipes

Recipes, meal plans and shopping lists, with nutrition per ingredient from
USDA FoodData Central, in CT 102 (`tofu/tandoor.tf`, 2 cores, 2 GB RAM,
16 GB on `local-lvm`). PostgreSQL and Tandoor's official image (run by
Podman) live inside it; nothing is on ZFS. It's at
`http://tandoor.home.arpa`, and `https://tandoor.<tailnet>.ts.net` on your
tailnet. Your login's password is `tandoor/admin-password`.

```sh
cd ansible
VIA_LAN=1 ansible-playbook playbooks/tandoor.yml             # install, settings, login, nightly backup
VIA_LAN=1 ansible-playbook playbooks/tandoor-nutrition.yml   # foods and USDA nutrients
```

Backups, restoring, updating and the USDA key: [docs/TANDOOR.md](docs/TANDOOR.md).

## Workout coach (Speediance MCP + Claude Code)

A self-hosted stand-in for the GM Manager connector, in CT 103
(`tofu/workout.tf`, 2 cores, 4 GB RAM, 16 GB on `local-lvm`):
[speediance-mcp](https://github.com/labatt/speediance-mcp), pinned to a
commit, run by Claude Code over stdio, and reached from claude.ai and the
Claude app through Remote Control (outbound only; nothing is exposed).
Nothing is on ZFS. One command does it all, including the two sign-ins that
need you:

```sh
scripts/workout-setup.sh
```

The GM Manager import, client types, backups and updating:
[docs/WORKOUT.md](docs/WORKOUT.md).

## VMs: Home Assistant OS and Fedora CoreOS

Both are defined in code and off until you say yes: `scripts/bootstrap.sh`
(through `setup-bitwarden.sh`) asks once whether to create each and saves the
answer to `.env` (`TF_VAR_haos_enabled`, `TF_VAR_fedora_enabled`; change it
later with `scripts/env-set.sh`). Then:

```sh
scripts/token-role.sh guests                              # the read-only token can't create VMs
cd ansible && VIA_LAN=1 ansible-playbook playbooks/vm-media.yml   # media for the VMs you turned on
cd .. && scripts/apply.sh                                 # creates the VMs
cd ansible && ansible-playbook playbooks/fedora.yml               # finishes Fedora CoreOS
VIA_LAN=1 ansible-playbook playbooks/haos.yml                     # Home Assistant onboarding
```

**Home Assistant OS** (`tofu/haos.tf`): VM 110, q35, UEFI, 2 cores, 4 GB
RAM, 32 GB disk on `local-lvm` (the local drives, never ZFS). Proxmox can't unpack HAOS's `.xz` image, so
`vm-media.yml` (via `haos-image.yml`) does, and tofu imports it over the
provider's root SSH connection to the node. The version in
`ansible/inventory/group_vars/proxmox/haos.yml` only matters for the first
boot: HAOS updates itself afterwards. `playbooks/haos.yml` does the
onboarding through Home Assistant's API: the owner account (password
`haos/owner-password` in Bitwarden), location, units, time zone, analytics
off, and any extra accounts. Home Assistant's own config isn't in code: it's
backed up to Google Drive and restored from there ([docs/HAOS.md](docs/HAOS.md)).

**Fedora CoreOS** (`tofu/fedora.tf`, settings in
`ansible/inventory/group_vars/all/fedora.yml`): VM 111, 4 cores, 8 GB RAM,
64 GB disk on `local-lvm`, fixed MAC, address from UniFi (reserved), set up by
[machine-setup](https://github.com/philng/machine-setup)'s `coreos` profile
(image `ghcr.io/philng/machine-setup-coreos:stable`):

1. `vm-media.yml` downloads Fedora CoreOS's Proxmox VE image (stable
   stream, checked against its SHA-256) to `local`, and writes your GitHub
   SSH keys to `.generated/` for tofu.
2. `apply.sh` creates the VM from that image, with a cloud-init drive that
   CoreOS reads for its hostname, DHCP network and the `core` user's SSH
   keys. Nothing secret goes on the node.
3. `fedora.yml` switches it to machine-setup's image (the GHCR read token is
   `machine-setup/ghcr-token` in Bitwarden, asked by `setup-bitwarden.sh`)
   and restarts it, then makes your login, joins Tailscale, clones
   machine-setup and runs its `bootstrap.sh --profile coreos` as you. From
   then on machine-setup keeps it current on its own: image updates with a
   4am restart, and it pulls and re-applies itself every 30 minutes.
   Containers go in machine-setup's `containers` list.

Re-running `fedora.yml` pulls machine-setup and runs bootstrap.sh again,
which changes nothing when nothing changed.

## Rebuilding from scratch

The goal: recreate an almost identical setup on a fresh Proxmox install with
as little manual work as possible. Every script here is safe to re-run, and
settings go in through scripts (`scripts/setup-bitwarden.sh`,
`scripts/env-set.sh`, `scripts/home-set.sh`), not hand edits. The repo is
written as if it were public: your addresses and the guests' MACs live in
`ansible/inventory/group_vars/all/home.yml` (git-ignored, with a copy in
Bitwarden that `setup-bitwarden.sh` restores).

**Unavoidable manual steps**
1. Install Proxmox VE, and set the node name and the LAN address.
2. Recreate the ZFS pools, or import them from the old disks. This repo never
   touches storage ([docs/SAFETY.md](docs/SAFETY.md)).
3. Turn on Secrets Manager and create the machine account token in the
   Bitwarden web app, once ([docs/BITWARDEN.md](docs/BITWARDEN.md#one-time-setup)).
   If you use unifi-infra too, give the same `proxmox-infra` machine account
   *Can read, write* on its project there, once; `setup-bitwarden.sh` does
   the rest ([docs/BITWARDEN.md](docs/BITWARDEN.md#one-machine-account-for-both-repos)).
4. Create the Tailscale OAuth credential in the admin console, once
   ([docs/TAILSCALE.md](docs/TAILSCALE.md)), with the extra scopes if the
   node is [hardened](docs/TAILSCALE.md#hardening-the-node).
5. Home Assistant: the Google Drive backup setup, once, and its Tailscale
   add-on ([docs/HAOS.md](docs/HAOS.md)). Onboarding is automated
   (`playbooks/haos.yml`); restoring a backup instead is a few clicks.
6. Fedora CoreOS: a GitHub token with only `read:packages` for
   machine-setup's private image, pasted when `setup-bitwarden.sh` asks;
   and what machine-setup itself leaves to you, once: run `claude` to sign
   in to Claude Code. After rebuilding the VM, forget its old SSH host key
   first (`ssh-keygen -R fedora-coreos.home.arpa`, and the same for
   `fedora-coreos.<tailnet>.ts.net`). sideout-autoregister, if you use it: move it
   over with `scripts/move-sideout.sh`, or run its `./sideout setup` once
   for the Google and CourtReserve logins ([docs/SIDEOUT.md](docs/SIDEOUT.md)).
   It then updates itself from its published image.
7. Bitwarden personal API key, for the browser logins in your vault: copy
   it from the web vault (*Settings → Security → Keys → View API key*) when
   `setup-bitwarden.sh` asks, and type your master password whenever
   `scripts/vault-logins.sh` runs ([docs/BITWARDEN.md](docs/BITWARDEN.md#browser-logins-in-your-vault)).
8. Tandoor: a free USDA FoodData Central API key (name and email at
   <https://fdc.nal.usda.gov/api-key-signup>), pasted when
   `setup-bitwarden.sh` asks. Without it Tandoor still works, but fetches
   only 50 foods' nutrients a day ([docs/TANDOOR.md](docs/TANDOOR.md)).
9. Workout coach: your Speediance email and password, pasted when
   `setup-bitwarden.sh` asks; Claude Code's sign-in and Remote Control's
   first-run questions, which `scripts/workout-setup.sh` walks you through;
   adding the machine to your Workout project in the Claude app; the GM
   Manager export, which the script stores in Bitwarden from your Downloads
   folder ([docs/WORKOUT.md](docs/WORKOUT.md#manual-steps-cant-be-scripted)).
10. Drive backups: `scripts/drive-backup-setup.sh` on your computer once
   (Google sign-in in a browser), with the same token as `.env`
   ([docs/BACKUPS.md](docs/BACKUPS.md)).
11. UniFi: the guests' VLANs tagged on the node's switch port, a DHCP reservation
   for each guest's MAC (`scripts/hosts.sh` lists them) with its name, so
   `fedora-coreos.home.arpa` and the rest resolve, and each network's
   DHCP DNS pointed at AdGuard ([docs/NETWORK.md](docs/NETWORK.md#networks-unifi-decides-the-server-follows)).
12. Claude admin VM, if you use it: the `proxmox-infra-claude` machine
   account and its token in the Bitwarden web app, Claude Code's sign-in,
   and your phone's two Shortcuts; `scripts/claude-admin-setup.sh` does the
   rest ([docs/CLAUDE-ADMIN.md](docs/CLAUDE-ADMIN.md#setting-it-up)).

**Then, in order**
```sh
scripts/bootstrap.sh                 # tools, .env, Bitwarden, API token, Tailscale login
scripts/doctor.sh                    # read-only check, prints fixes
scripts/token-role.sh guests         # let tofu create guests (no storage rights)
cd ansible
VIA_LAN=1 ansible-playbook playbooks/lxc-template.yml   # Debian template for the containers
VIA_LAN=1 ansible-playbook playbooks/vm-media.yml       # HAOS and Fedora CoreOS images
cd ..
scripts/apply.sh                     # secrets, tailnet policy, MagicDNS, creates the guests and VMs
cd ansible
VIA_LAN=1 ansible-playbook playbooks/proxmox-host.yml   # repos, root keys, key-only SSH
VIA_LAN=1 ansible-playbook playbooks/lxc-guests.yml     # bind mounts, Samba, AdGuard Home
VIA_LAN=1 ansible-playbook playbooks/users.yml          # your login everywhere
VIA_LAN=1 ansible-playbook playbooks/tailscale.yml      # join the tailnet
VIA_LAN=1 ansible-playbook playbooks/firewall.yml
VIA_LAN=1 ansible-playbook playbooks/app-config.yml     # Samba, AdGuard configs
VIA_LAN=1 ansible-playbook playbooks/tandoor.yml        # Tandoor Recipes: database, app, login, backups
VIA_LAN=1 ansible-playbook playbooks/tandoor-nutrition.yml   # Tandoor: foods and USDA nutrients
VIA_LAN=1 ansible-playbook playbooks/workout.yml        # Speediance MCP, Claude Code, backups (then scripts/workout-setup.sh for the sign-ins)
ansible-playbook playbooks/fedora.yml                   # Fedora CoreOS: image, login, Tailscale, machine-setup
VIA_LAN=1 ansible-playbook playbooks/haos.yml           # Home Assistant: onboarding, accounts
cd ..
scripts/vault-logins.sh              # browser logins into your Bitwarden vault (Homelab folder)
```

How the containers get built: `tofu/guests.tf` creates fileserver (CT 100)
and adguard (CT 101), `tofu/tandoor.tf` tandoor (CT 102) and `tofu/workout.tf` workout (CT 103), from the Debian template that `lxc-template.yml`
downloads, with the same IDs, MACs, sizes and VLANs; UniFi hands out their
addresses. Then
`lxc-guests.yml` does what only root can: the fileserver's bind mounts of
the data folders (`ansible/inventory/host_vars/fileserver/lxc.yml`), plus
Python, Samba and AdGuard Home. Finally
`app-config.yml` writes their settings. On a fresh install it sets up the
Samba users and AdGuard's login from Bitwarden. Differences from the
originals: Debian 13 instead of whatever they were built from, and adguard
without `keyctl`, which only root can set and AdGuard doesn't need.

**Captured in the repo:** the node's apt repos, SSH and firewall rules; your
login and SSH keys on every machine; every password and key (made by tofu,
kept in Bitwarden); the Tailscale policy, MagicDNS and auth key; the
guest definitions (`tofu/guests.tf`), their OS template, bind mounts and
the packages inside (Samba, AdGuard Home); the Samba and AdGuard configs and
Samba users; local DNS names (`dns/hosts.json`); the HAOS VM definition;
the Fedora VM, its unattended install and its machine-setup run; Tandoor's
container, database, settings, login, backups (local and Google Drive) and
nutrition data; the workout container, speediance-mcp, its Speediance
sign-in, Claude Code and its settings, the Remote Control service and the
coaching memory backups.

**Not captured yet:**
- **ZFS pools and the data on them.** Restore them from your own backups.
- **The node's network config** (bridges, VLANs). Done by hand with console
  access ([docs/NETWORK.md](docs/NETWORK.md)).
- **Home Assistant's own setup.** The VM is defined; its config comes back
  from its Google Drive backups ([docs/HAOS.md](docs/HAOS.md)).
- **Claude Code's sign-in** on the workout container (a browser sign-in;
  `scripts/workout-setup.sh` runs it) ([docs/WORKOUT.md](docs/WORKOUT.md)).
- **UniFi.** Its DHCP reservations and DNS records are entered by hand from
  `dns/hosts.json`.

## Not in Git

`.env` (only the Bitwarden access token), `*.tfstate`, `ansible/inventory/hosts.yml`,
and the generated `ansible/inventory/group_vars/all/bitwarden_ids.yml`.
State is always encrypted, with the passphrase kept in Bitwarden (and a
copy in your vault). `scripts/apply.sh` copies the state to Google Drive
after every apply ([docs/BACKUPS.md](docs/BACKUPS.md)).
