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
2. `cp .env.example .env` and paste the token, then load it:
   `set -a; source .env; set +a`
3. `cd tofu && tofu init`, then commit `tofu/.terraform.lock.hcl`.
4. `pip install pre-commit && pre-commit install` (needs `tofu` and `jq`).

## Adopting the existing guests

Follow the steps at the top of `tofu/imports.tf`. The key rules:
- every guest gets the lifecycle guards from `tofu/guests.tf.example`
- **never apply until `scripts/check-plan.sh` passes and the plan shows no
  changes to the existing guests.**

## Everyday use

```sh
PVE_SSH=root@pve.lan scripts/pre-apply.sh   # backups + ZFS snapshot
scripts/check-plan.sh                       # plan, refuse anything risky
(cd tofu && tofu apply safe.tfplan)         # apply exactly that plan

cd ansible
ansible-playbook playbooks/proxmox-host.yml                 # repos, baseline
ansible-playbook playbooks/proxmox-host.yml --tags updates  # package upgrades
```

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

`.env`, `*.tfstate`, `ansible/inventory/hosts.yml`. Back up the state file
(or enable encryption in `tofu/versions.tf` and store it somewhere safe).
