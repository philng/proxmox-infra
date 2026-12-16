# Updates

## On their own: security updates

Every day the Proxmox host and the containers (fileserver, adguard, tandoor, workout) install
security updates from Debian's security archive (Debian's
`unattended-upgrades`). Proxmox's own packages and normal upgrades are left
for you. Nothing reboots. `proxmox-host.yml`, `lxc-guests.yml` and
`updates.yml` set this up, so a rebuilt machine gets it too. Switch it off
with `auto_security_updates: false` in
`ansible/inventory/group_vars/all/updates.yml` and run one of them.

What it did: `/var/log/unattended-upgrades/unattended-upgrades.log` on each
machine.

## When you choose: everything else

```sh
cd ansible
ansible-playbook playbooks/updates.yml --check   # lists what would update
ansible-playbook playbooks/updates.yml
```

- **Host and containers:** every upgradable package (`apt dist-upgrade`, no
  autoremove). Proxmox upgrades can bring a new kernel. Nothing here
  touches the ZFS pools.
- **AdGuard Home:** its own updater (`AdGuardHome --update`). DNS is down
  for a few seconds while it restarts.
- **Tandoor Recipes** is pinned (`tandoor_version` in
  `ansible/inventory/host_vars/tandoor/tandoor.yml`). To update, change the
  version and run `playbooks/tandoor.yml`: it backs up the database and
  photos, then pulls the new image, and Tandoor migrates its database as it
  starts ([TANDOOR.md](TANDOOR.md)).
- **Claude Code** on the workout container comes from Anthropic's apt
  repository, so the package upgrade above updates it. **speediance-mcp**
  is pinned (`speediance_mcp_version` in
  `ansible/inventory/host_vars/workout/workout.yml`): bump the commit and run
  `playbooks/workout.yml` ([WORKOUT.md](WORKOUT.md#updating)).
- **Container template:** the newest Debian build, so a rebuilt container
  starts current. Running containers aren't touched.

Nothing reboots. The end of the run lists what needs one: `pct reboot <id>`
for a container, the node when convenient. Use `--limit` for one machine,
e.g. `--limit adguard`. Only machines in `hosts.yml` are touched.

## Not handled here

- **Home Assistant OS** updates itself: Settings > System > Updates in Home
  Assistant (it can also update automatically). Its image only matters for
  a fresh install (`playbooks/haos-image.yml`).
- **Fedora** is on hold; machine-setup handles it when it's back.
