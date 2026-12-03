# App configs

`ansible-playbook playbooks/app-config-pull.yml` fills this folder with the
live configs, one folder per guest:

| Guest | Files |
|---|---|
| fileserver | `smb.conf` (Cockpit's registry shares folded in), `exports`, `samba-registry.before-repo.conf` (reference only) |
| adguard | `AdGuardHome.yaml` (password hashes and TLS key stripped) |

Samba users are listed in `inventory/host_vars/fileserver/samba.yml`.
Edit, then push with `playbooks/app-config.yml` (see docs/APP-CONFIG.md).
