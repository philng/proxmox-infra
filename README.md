# proxmox-infra

Infrastructure for my Proxmox homelab: the node and its guests
(fileserver, AdGuard, Fedora server, Home Assistant OS). App config for the Fedora server lives
in its own repo; this repo only owns the *machine*.

```
tofu/      VM/LXC definitions (OpenTofu + bpg/proxmox provider)
ansible/   Proxmox host baseline and guest-level basics
```

**Storage is off limits.** This repo never creates, changes or destroys ZFS
pools, datasets, disks or Proxmox storage entries. See
[docs/SAFETY.md](docs/SAFETY.md) for the guardrails and the pre-apply routine.

```
scripts/   safety checks (plan check, pre-apply backup + snapshot, guards)
docs/      SAFETY.md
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

1. **By hand, in the Bitwarden web app:** turn on Secrets Manager and create
   a machine account with an access token
   ([docs/BITWARDEN.md](docs/BITWARDEN.md#one-time-setup), about 5 minutes).
   Bitwarden has no API for this part.
2. **Everything else:**
   ```sh
   PVE_SSH=root@pve scripts/bootstrap.sh
   ```
   It installs the tools ([Tools](#tools)) and the pre-commit hooks, then
   asks for the Bitwarden token, creates the project and the state
   passphrase, creates the read-only Proxmox API token on the node over SSH
   and stores it, and asks for the Tailscale secrets. Leave out `PVE_SSH`
   to paste the Proxmox token yourself. The token can only read; swap it for
   the narrow `TofuGuests` role in [docs/SAFETY.md](docs/SAFETY.md#api-token)
   once you want tofu to manage guests.
3. `source scripts/load-secrets.sh`, then `cd tofu && tofu init`, and commit
   `tofu/.terraform.lock.hcl`.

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
PVE_SSH=root@pve.lan scripts/pre-apply.sh   # backups + ZFS snapshot
scripts/check-plan.sh                       # plan, refuse anything risky
(cd tofu && tofu apply safe.tfplan)         # apply exactly that plan

cd ansible
ansible-playbook playbooks/proxmox-host.yml                 # repos, baseline
ansible-playbook playbooks/proxmox-host.yml --tags updates  # package upgrades
ansible-playbook playbooks/rotate-credentials.yml           # on demand only
ansible-playbook playbooks/tailscale.yml                    # join the tailnet
```

The host baseline also enforces break-glass SSH: an exact list of root keys
from `ansible/inventory/group_vars/proxmox/ssh.yml`, with key-only sshd on
the LAN. See [docs/BITWARDEN.md](docs/BITWARDEN.md#break-glass-ssh).

Package upgrades only run with `--tags updates`, because they bring new
kernels and ZFS modules. Snapshot first and reboot afterwards.

## Home Assistant OS

Defined in `tofu/haos.tf` (q35, UEFI, 2 cores, 4 GB RAM, 32 GB disk on
`local-zfs`). Creating it takes two steps, because Proxmox can't unpack the
`.xz` image itself:

```sh
cd ansible && ansible-playbook playbooks/haos-image.yml   # image -> local:iso
cd .. && scripts/check-plan.sh && (cd tofu && tofu apply safe.tfplan)
```

This needs the `TofuGuests` token, not the read-only one. The disk import
runs over the provider's root SSH connection to the node. The image version
lives in `ansible/inventory/group_vars/proxmox/haos.yml` and only matters for
the first boot: HAOS updates itself afterwards.

## Not in Git

`.env` (only the Bitwarden access token), `*.tfstate`, `ansible/inventory/hosts.yml`,
and the generated `ansible/inventory/group_vars/all/bitwarden_ids.yml`.
State is always encrypted, with the passphrase kept in Bitwarden. Still keep
a copy of the state file somewhere off the node.
