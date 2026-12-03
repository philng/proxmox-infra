# App configs: fileserver and AdGuard

Two playbooks keep the guests' app configs in git. Both reach the LXCs
through the node with `pct`, so the guests need no SSH. Use `VIA_LAN=1`
until the node is on Tailscale.

| Guest | Files in `ansible/files/apps/<guest>/` | Live path |
|---|---|---|
| fileserver (CT 100) | `smb.conf` | `/etc/samba/smb.conf` |
| | `exports` | `/etc/exports` |
| | `samba-users.txt` (reference only) | from `pdbedit -L` |
| adguard (CT 101) | `AdGuardHome.yaml` | `/opt/AdGuardHome/AdGuardHome.yaml` |

## Back up: pull the live configs into git

```sh
source scripts/load-secrets.sh
cd ansible
VIA_LAN=1 ansible-playbook playbooks/app-config-pull.yml
git diff files/apps        # see what changed since the last pull
git add files/apps && git commit -m "Pull app configs"
```

Nothing on the guests changes. Run it again whenever you change something in
the AdGuard web UI or by hand, so git stays current.

No secrets reach the repo:
- Samba password hashes stay in the guest's passdb. Only usernames are
  listed. Add or change a Samba password inside the guest:
  `pct exec 100 -- smbpasswd -a NAME`.
- AdGuard user password hashes become `KEPT_FROM_LIVE`, and the TLS private
  key and certificate are blanked. The push always keeps the live values.

## Change: edit the files and push

Edit the files in `ansible/files/apps/`, then preview. Nothing changes with
`--check`:

```sh
VIA_LAN=1 ansible-playbook playbooks/app-config.yml --check --diff
VIA_LAN=1 ansible-playbook playbooks/app-config.yml --diff
```

Add `--limit fileserver` or `--limit adguard` to touch one guest.

What the push does:
- **smb.conf** is checked with `testparm` inside the guest first. A broken
  file is refused and the live one stays. On a change, smbd reloads, so
  connected clients stay connected.
- **exports** is copied, then `exportfs -ra` applies it.
- **AdGuardHome.yaml** is merged with the live users and TLS key, checked
  with `AdGuardHome --check-config`, and written only if a setting differs
  (formatting alone never counts). AdGuard then restarts, so DNS drops for
  a second or two.
- Every replaced file is kept next to the original with a timestamp
  suffix, for example `/etc/samba/smb.conf.12345.2026-12-03@10:00:00~`.
- A file that isn't in the repo is skipped.

Commit your edits once the push looks right.

## Rolling back

Check out the old version from git and push again:

```sh
git checkout HEAD~1 -- ansible/files/apps/fileserver/smb.conf
VIA_LAN=1 ansible-playbook playbooks/app-config.yml --limit fileserver --diff
```

Or copy the timestamped backup over the live file inside the guest.

## Notes

- AdGuard users (web UI logins) can't be managed from the repo. Change them
  in the AdGuard UI.
- If you change settings in the AdGuard UI, pull before you next push.
  Otherwise the push puts back the repo's older settings. `--check --diff`
  shows this.
- If AdGuard lives somewhere other than `/opt/AdGuardHome`, add
  `-e adguard_dir=/path`.
