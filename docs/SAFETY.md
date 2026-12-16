# Keeping the ZFS pools safe

The pools hold the data that matters. This repo is built so that nothing in
it can modify or destroy them, and so that a mistake in the guest code gets
caught before it reaches the node.

## What this repo never touches

- **ZFS pools and datasets.** They are created and changed by hand on the
  node. The tofu provider can't manage pools anyway, and the Ansible playbooks
  have no tasks for `zpool`, `zfs`, disks, partitions or mounts.
- **Proxmox storage entries** (Datacenter → Storage, e.g. `local-zfs`). Guests
  refer to them by name only. See `tofu/storage.tf`.
- **Guest disks and mount points**, once a guest exists. Every guest carries
  `ignore_changes` on its disks and mount points (template:
  `tofu/guests.tf.example`), so tofu never resizes, moves or recreates them.
  Change disks in the Proxmox UI.

`scripts/check-guards.sh` enforces all three on every commit (pre-commit) and
every PR (GitHub Actions).

## Layers of protection

| Layer | Stops |
|---|---|
| Read-only token (`PVEAuditor`) during import | Any write at all. Proxmox refuses it. |
| Narrow `TofuGuests` role afterwards | Storage admin (`Datastore.Allocate`), node changes (`Sys.Modify`), permissions changes. |
| `prevent_destroy` on every guest | Any plan that deletes or replaces a guest (and with it, its volumes). |
| `ignore_changes` on disks and mount points | Disk resizes, moves and detaches. |
| `scripts/check-plan.sh` | Any plan with a delete, a replace, a storage resource, or a disk/mount point change. It also asks the node the type of every new or changed guest disk's storage and refuses ZFS (or a storage it can't identify). |
| Guest storage on the local drives | `vm_datastore` (VMs) and `lxc_rootfs_storage` (containers) are `local-lvm`; tofu's validation and CI refuse a storage named like ZFS. |
| CI and pre-commit | Code that drops a guard, adds storage resources, or lets Ansible touch storage. |
| The Claude admin gate (`docs/CLAUDE-ADMIN.md`) | The admin VM running `zfs`, `zpool` or `pvesm`, touching the fileserver or a bind-mounted guest, or writing anything outside a window you opened. Enforced on the node. |

## API token

**Phase 1, mirroring the existing setup: read only.**

```sh
# On the node
pveum user add tofu@pve
pveum user token add tofu@pve automation --privsep 1
pveum acl modify / --users tofu@pve --roles PVEAuditor
pveum acl modify / --tokens 'tofu@pve!automation' --roles PVEAuditor
```

The token is privilege-separated, so it only gets what both it **and** the
user `tofu@pve` have: both need the role.

Store the token in Bitwarden as `proxmox/api-token` (docs/BITWARDEN.md).
`tofu plan` and the import apply only read from Proxmox and write local
state, so this is all they need. If any plan tries to change something, the
API refuses it.

**Phase 2, managing guests: a narrow role with no storage admin.**

```sh
scripts/token-role.sh guests     # switch (readonly to go back)
scripts/token-role.sh status
```

The token value stays the same, so Bitwarden needs no change. The script
runs the equivalent of:

```sh
pveum role add TofuGuests -privs "VM.Allocate VM.Audit VM.Clone \
  VM.Config.CDROM VM.Config.CPU VM.Config.Cloudinit VM.Config.Disk \
  VM.Config.HWType VM.Config.Memory VM.Config.Network VM.Config.Options \
  VM.Migrate VM.PowerMgmt Datastore.AllocateSpace Datastore.Audit \
  SDN.Use Sys.Audit VM.GuestAgent.Audit"   # the last one on Proxmox 9+ only

pveum acl modify / --users tofu@pve --roles TofuGuests
pveum acl modify / --tokens 'tofu@pve!automation' --roles TofuGuests
pveum acl delete / --users tofu@pve --roles PVEAuditor
pveum acl delete / --tokens 'tofu@pve!automation' --roles PVEAuditor
```

Left out on purpose: `Datastore.Allocate` (create/remove/edit storage),
`Sys.Modify` and `Sys.PowerMgmt` (node settings, reboots),
`Permissions.Modify`, `User.Modify`. `Datastore.AllocateSpace` only lets the
token create volumes for *new* guests on an existing storage. It cannot
change the storage or the pool.

Bind mounts of host datasets into containers can only be set by `root@pam`,
so the token can never add or change them. They are listed in
`ansible/inventory/host_vars/<guest>/lxc.yml`, and
`ansible/playbooks/lxc-guests.yml` adds missing ones with `pct set` on the
node. It only adds: a mount whose container path already exists is never
changed or removed, and it stops if a host folder doesn't exist rather than
create it.

## Before any apply that changes real guests

```sh
scripts/apply.sh     # extra args go to tofu plan, e.g. -target=...
```

It plans, runs `scripts/check-plan.sh` (which refuses any delete, replace,
storage change, disk/mount point change, or guest disk on ZFS), shows what changes and asks,
then applies exactly the checked plan. Never run a bare `tofu apply`: it
makes a new plan that hasn't been checked.

Nothing in this repo writes to the ZFS pools: no snapshots, no datasets, no
pool commands. Containers and VMs live on the local drives (`local`,
`local-lvm`); the pools only reach the fileserver as its bind-mounted
shares. Older versions took `pre-tofu-*` snapshots before applies; list any
that are left with `zfs list -t snapshot | grep pre-tofu` and remove them
yourself if you like.
