# Keeping the ZFS pools safe

The pools hold the data that matters. **Project rule: nothing on ZFS
changes.** Nothing in this repo writes to a pool: no pool, dataset or
snapshot changes, and no guest disk or install media goes on ZFS (guest
disks are on `local-lvm`, media on `local`, both on the local drives). A
mistake in the guest code gets caught before it reaches the node.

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
| `scripts/check-plan.sh` | Any plan with a delete, a replace, a storage resource, or a disk/mount point change. |
| Guest disks on the local drives only | `vm_datastore` (VMs) and `lxc_rootfs_storage` (containers) are `local-lvm`. CI refuses a storage named like ZFS, and `scripts/check-plan.sh` asks the node each new or changed guest disk's storage type and refuses ZFS. |
| CI and pre-commit | Code that drops a guard, adds storage resources, or lets Ansible touch storage. |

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
  SDN.Use Sys.Audit"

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

One command does both steps below:

```sh
scripts/apply.sh     # extra args go to tofu plan, e.g. -target=...
```

By hand:

1. **Plan and check:**
   ```sh
   scripts/check-plan.sh
   ```
   It refuses any delete, replace, storage change, disk/mount point change,
   or a new or changed guest disk on a ZFS storage.
2. **Apply exactly the checked plan:**
   ```sh
   cd tofu && tofu apply safe.tfplan
   ```
   Never run a bare `tofu apply`. It makes a new plan that hasn't been checked.

**Project rule: nothing on ZFS changes, not even a snapshot.** This repo
used to snapshot every pool before an apply; that's gone, because a snapshot
is a write to the pool. Your real safety net for the guests is a vzdump/PBS
backup, and for the pools your own backups, both outside this repo.
