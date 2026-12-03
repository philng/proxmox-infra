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
installed per repo, so nothing on your system changes.

1. Install [mise](https://mise.jdx.dev), a single binary: `brew install mise`
   (macOS) or `curl https://mise.run | sh` (Linux/macOS, puts it in
   `~/.local/bin`).
2. Hook it into your shell, so the tools are on PATH only inside this repo:
   `echo 'eval "$(mise activate zsh)"' >> ~/.zshrc` (use `bash` and
   `~/.bashrc` for bash), then open a new terminal.
3. In the repo:
   ```sh
   mise trust && mise install   # tofu, jq, bws, Python
   mise run setup               # Ansible, pre-commit, collections -> .venv/, .ansible/
   mise run doctor              # prints the versions in use
   ```

To remove it all: delete `.venv/` and `.ansible/`, and run `mise prune`.
Without the shell hook, prefix commands with `mise exec --`.

## One-time setup

1. **Read-only API token.** On the node:
   ```sh
   pveum user add tofu@pve
   pveum user token add tofu@pve automation --privsep 1
   pveum acl modify / --tokens 'tofu@pve!automation' --roles PVEAuditor
   ```
   This token can only read. Swap it for the narrow `TofuGuests` role in
   [docs/SAFETY.md](docs/SAFETY.md#api-token) once the import is done and
   you want tofu to manage guests.
2. **Bitwarden.** Follow [docs/BITWARDEN.md](docs/BITWARDEN.md): one project,
   one machine account, and the API token from step 1 stored as
   `proxmox/api-token`. `.env` holds only the Bitwarden access token.
3. `source scripts/load-secrets.sh`, then `cd tofu && tofu init`, and commit
   `tofu/.terraform.lock.hcl`.
4. `mise run setup` (see [Tools](#tools)) installs the pre-commit hooks.
   They block commits that contain secrets (gitleaks, private keys, `.env`,
   state).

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
