# App configs: fileserver and AdGuard

Both guests are managed from this repo. The fileserver's shares, NFS exports
and Samba users live in git, and Cockpit's web UI can be switched off.
AdGuard's settings live in git too; its dashboard is for logs and stats.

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
  `fileserver_allowed_clients` (`ansible/inventory/host_vars/fileserver/network.yml`:
  your home networks from `group_vars/all/lan.yml`, plus the IPv6 prefixes on
  the fileserver's LAN interface)
- an `exports` line that exports to anyone else, including a wildcard or a
  share with no client at all (which means everyone)

The first pull adds `hosts allow = <home LAN> 127.0.0.1` to the repo's
`smb.conf` if it has none, so you'll see it in `git diff`. Pushing that
also stops anything outside the LAN from connecting. The tailnet policy
blocks SMB and NFS too (docs/NETWORK.md).

## No printer or home-folder sharing

Debian's default `smb.conf` shares every printer (`[printers]`, `[print$]`)
and runs Samba's print spooler. The fileserver has no printers, so the pull
removes both sections and puts these in `[global]` (the push does the same to
the repo copy first, so an older copy is fixed without a re-pull; review it
with `git diff`):

```
load printers = no
printing = bsd
printcap name = /dev/null
disable spoolss = yes
```

`app-config.yml` refuses to push an `smb.conf` that still shares printers.

The pull also removes `[homes]`, Samba's default share that offers every
user's home folder under their own name. Shares are listed one by one in
`smb.conf`, and the push refuses a `[homes]` section.
The settings live in `ansible/inventory/host_vars/fileserver/printing.yml`.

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
  user to their Bitwarden password; `-e '{"samba_reset_users": ["NAME"]}'`
  resets just those. Users in Samba but not in either list
  are reported, never deleted.
- **Remove a user:** move the name from `samba_users` to
  `samba_users_absent` in `samba.yml`. The push runs `smbpasswd -x` for it
  (the preview says "Would remove"). Only the Samba login goes; the Linux
  account and its files stay. It refuses while `smb.conf` still names the
  user in `valid users`, `write list` and similar.
- **Rotate a password:** set `credential_rotation = { "samba-<name>" = 1 }`
  in your tfvars, run `scripts/apply.sh`, then push with
  `-e samba_set_passwords=true`.
- **Who can write:** `host_vars/fileserver/share-group.yml` names one Linux
  group (with its GID) and its members. Each push puts the members in the
  group, adds `create mask = 0664` and `directory mask = 2775` to every share
  in the repo copy of `smb.conf`, and makes the share folders group-writable
  (folders g+rwxs, files g+rw; only what lacks it, and the preview counts
  them). Owners never change and there's no `force user`: each file keeps
  the account that made it. A rebuilt container gets the group with the same
  GID; an existing one with another GID stops the push. Leave a share out
  with `samba_share_group_skip`.
- Every replaced file is kept next to the original with a timestamp
  suffix, for example `/etc/samba/smb.conf.12345.2026-12-03@10:00:00~`.

Commit once the push looks right.

## AdGuard

AdGuard is managed from the repo too: blocklists, upstream DNS, rewrites,
clients and every other setting live in
`ansible/files/apps/adguard/AdGuardHome.yaml`. Use the dashboard for the
query log and stats; settings changed there are reset by the next push.

```sh
# Once, to seed the repo from what's running now (then commit it):
VIA_LAN=1 ansible-playbook playbooks/app-config-pull.yml --limit adguard

# Every change: edit AdGuardHome.yaml, preview, push, commit.
VIA_LAN=1 ansible-playbook playbooks/app-config.yml --limit adguard --check --diff
VIA_LAN=1 ansible-playbook playbooks/app-config.yml --limit adguard --diff
```

- **Login:** the dashboard password is `adguard/admin-password` in
  Bitwarden, made by `scripts/apply.sh` (OpenTofu). The push writes its
  bcrypt hash into the live file; neither the password nor the hash is in
  git (the repo copy says `KEPT_FROM_LIVE`). The first push after
  `scripts/apply.sh` changes the password to that one; the username stays
  as it is unless you set `adguard_admin_user`. Read the password with
  `bws secret list | jq -r '.[] | select(.key=="adguard/admin-password") .value'`.
  Until the secret exists, the live login is left alone.
- **TLS:** the private key and certificate stay in the live file only.
- The push validates with `AdGuardHome --check-config`, writes only when a
  setting differs (formatting alone never counts), keeps a timestamped
  backup, and restarts AdGuard, so DNS drops for a second or two.
- Changed something in the dashboard and want to keep it? Pull, review
  `git diff`, commit. Otherwise the next push puts the repo's version back
  (`--check --diff` shows exactly what).
- If AdGuard lives somewhere other than `/opt/AdGuardHome`, add
  `-e adguard_dir=/path`.

## On a freshly built container

After a rebuild (README "Rebuilding from scratch"), `playbooks/lxc-guests.yml`
installs Samba and AdGuard Home, and the same `app-config.yml` push sets them
up from the repo:
- **Samba:** Samba's user list starts empty, which the push normally refuses.
  `lxc-guests.yml` leaves a note (`/var/lib/proxmox-infra/samba-new`) when it
  installed Samba itself, so the push adds every user in `samba.yml` with its
  Bitwarden password, then removes the note.
- **AdGuard:** there's no live `AdGuardHome.yaml` yet, so the repo's file
  becomes the first one, with the login from Bitwarden (run
  `scripts/apply.sh` first). The service waits for that file, so AdGuard's
  setup wizard never runs. TLS starts without a certificate.

## Rolling back

Check out the old version from git and push again:

```sh
git checkout HEAD~1 -- ansible/files/apps/fileserver/smb.conf
VIA_LAN=1 ansible-playbook playbooks/app-config.yml --limit fileserver --diff
```

Or copy a timestamped backup over the live file inside the guest. To undo
the move to repo-only entirely, restore the first `smb.conf.*~` backup
(it has `include = registry`) and unmask Cockpit.
