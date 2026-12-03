# App configs

`ansible-playbook playbooks/app-config-pull.yml` fills this folder with the
live configs, one folder per guest:

| Guest | Files |
|---|---|
| fileserver | `smb.conf`, `samba-registry.conf` (Cockpit shares), `exports`, `samba-users.txt` (names only) |
| adguard | `AdGuardHome.yaml` (password hashes and TLS key stripped) |

Edit them here, then push with `playbooks/app-config.yml` (see docs/APP-CONFIG.md).

`samba-registry.conf` holds shares made in Cockpit's File Sharing page (the
Samba registry, `net conf list`). It only appears if you use that page.
