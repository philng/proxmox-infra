# App configs: fileserver and AdGuard

The fileserver is managed from this repo only: shares, NFS exports and
Samba users all live in git, and Cockpit's web UI can be switched off.
AdGuard keeps its own dashboard, and the repo records its settings.

Both playbooks reach the LXCs through the node with `pct`, so the guests
need no SSH. Use `VIA_LAN=1` until the node is on Tailscale.

| What | In the repo | Live |
|---|---|---|
| Samba shares and settings | `ansible/files/apps/fileserver/smb.conf` | `/etc/samba/smb.conf` |
| NFS exports | `ansible/files/apps/fileserver/exports` | `/etc/exports` |
| Samba users | `ansible/inventory/host_vars/fileserver/samba.yml` | `pdbedit -L` |
| Samba passwords | Bitwarden, `samba/<name>/password` | passdb in the guest |
| AdGuard | `ansible/files/apps/adguard/AdGuardHome.yaml` | `/opt/AdGuardHome/AdGuardHome.yaml` |

## Moving the fileserver to repo-only (once)

Cockpit's File Sharing page keeps shares in the Samba registry, and
`smb.conf` just says `include = registry`. The first pull folds those
shares into one plain `smb.conf`, so the repo holds every share.

```sh
source scripts/load-secrets.sh
cd ansible

# 1. Pull. Writes smb.conf (registry shares folded in), exports, a snapshot
#    of the registry for reference, and host_vars/fileserver/samba.yml with
#    the users Samba has today. Nothing on the guest changes.
VIA_LAN=1 ansible-playbook playbooks/app-config-pull.yml
git diff; git status            # read smb.conf: every share should be there

# 2. Preview, then push. smb.conf no longer reads the registry, so from now
#    on the repo's file is the only source of shares.
VIA_LAN=1 ansible-playbook playbooks/app-config.yml --limit fileserver --check --diff
VIA_LAN=1 ansible-playbook playbooks/app-config.yml --limit fileserver --diff

# 3. Check the shares from a client (Finder, Explorer, mount -t nfs ...).

# 4. Only then switch off Cockpit's web UI (stops and masks cockpit.socket;
#    nothing is uninstalled).
VIA_LAN=1 ansible-playbook playbooks/app-config.yml --limit fileserver -e disable_cockpit=true

cd .. && git add ansible && git commit -m "Fileserver config from the repo"
```

Existing Samba users keep their current passwords. The registry itself is
left in place, unused, so you can go back by restoring the `smb.conf`
backup (see Rolling back).

To bring Cockpit back:
`pct exec 100 -- systemctl unmask --now cockpit.socket`.

## LAN-only file sharing

Shares are only for the home LAN. `app-config.yml` refuses to push:
- an `smb.conf` without `hosts allow`, or one that allows anything outside
  `fileserver_allowed_clients` (`ansible/inventory/host_vars/fileserver/network.yml`,
  the home LAN by default)
- an `exports` line that exports to anyone else, including a wildcard or a
  share with no client at all (which means everyone)

The first pull adds `hosts allow = <home LAN> 127.0.0.1` to the repo's
`smb.conf` if it has none, so you'll see it in `git diff`. Pushing that
also stops anything outside the LAN from connecting. The tailnet policy
blocks SMB and NFS too (docs/NETWORK.md).

## Everyday changes

**A share or a Samba setting:** edit `ansible/files/apps/fileserver/smb.conf`.

**An NFS export:** edit `ansible/files/apps/fileserver/exports`.

**A new Samba user:** add the name to
`ansible/inventory/host_vars/fileserver/samba.yml`, then run
`scripts/apply.sh` from the repo root. OpenTofu generates the password into
Bitwarden as `samba/<name>/password`. Read it with
`bws secret list | jq -r '.[] | select(.key=="samba/<name>/password") .value'`.

Then preview and push:

```sh
cd ansible
VIA_LAN=1 ansible-playbook playbooks/app-config.yml --limit fileserver --check --diff
VIA_LAN=1 ansible-playbook playbooks/app-config.yml --limit fileserver --diff
```

What the push does:
- **smb.conf** is checked with `testparm` in the guest first; a broken file
  is refused and the live one stays. It also refuses a file that says
  `include = registry`. On a change smbd reloads, and connected clients
  stay connected.
- **exports** is copied, then `exportfs -ra` applies it.
- **Users:** a missing user gets a Linux account with no login shell and
  no home folder, and its Samba password from Bitwarden. Users already in
  Samba are left alone. `-e samba_set_passwords=true` resets every listed
  user to their Bitwarden password. Users in Samba but not in the list are
  reported, never deleted; remove one with `pct exec 100 -- smbpasswd -x NAME`.
- **Rotate a password:** set `credential_rotation = { "samba-<name>" = 1 }`
  in your tfvars, run `scripts/apply.sh`, then push with
  `-e samba_set_passwords=true`.
- Every replaced file is kept next to the original with a timestamp
  suffix, for example `/etc/samba/smb.conf.12345.2026-12-03@10:00:00~`.

Commit once the push looks right.

## AdGuard

AdGuard's dashboard stays the normal way to change it. The repo keeps a
backup you can diff and restore.

```sh
VIA_LAN=1 ansible-playbook playbooks/app-config-pull.yml --limit adguard   # after UI changes, then commit
VIA_LAN=1 ansible-playbook playbooks/app-config.yml --limit adguard --check --diff
```

- The pull replaces user password hashes with `KEPT_FROM_LIVE` and blanks
  the TLS key and certificate. The push always keeps the live values, so
  web UI logins can't be managed from the repo.
- The push merges, checks with `AdGuardHome --check-config`, and only writes
  when a setting differs (formatting alone never counts). AdGuard then
  restarts, so DNS drops for a second or two.
- Pull before you push: the push puts back the repo's settings, so UI
  changes since your last pull would be undone. `--check --diff` shows it.
- If AdGuard lives somewhere other than `/opt/AdGuardHome`, add
  `-e adguard_dir=/path`.

## Rolling back

Check out the old version from git and push again:

```sh
git checkout HEAD~1 -- ansible/files/apps/fileserver/smb.conf
VIA_LAN=1 ansible-playbook playbooks/app-config.yml --limit fileserver --diff
```

Or copy a timestamped backup over the live file inside the guest. To undo
the move to repo-only entirely, restore the first `smb.conf.*~` backup
(it has `include = registry`) and unmask Cockpit.
