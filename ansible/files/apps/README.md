# App configs

`ansible-playbook playbooks/app-config-pull.yml` fills this folder with the
live configs, one folder per guest:

| Guest | Files |
|---|---|
| fileserver | `smb.conf`, `exports`, `samba-users.txt` (names only) |
| adguard | `AdGuardHome.yaml` (password hashes and TLS key stripped) |

Edit them here, then push with `playbooks/app-config.yml` (see docs/APP-CONFIG.md).
