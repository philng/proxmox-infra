# Your login: one name everywhere

`admin_user` in `ansible/inventory/group_vars/all/users.yml` (default
`philng`) is your login on:

- the Proxmox host (shell, sudo) and the Proxmox web UI (`philng@pam`,
  Administrator role)
- every container and VM in `ansible/inventory/hosts.yml`
- Tailscale SSH (`ssh philng@<machine>` from your devices)
- the AdGuard dashboard login name
- Samba on the fileserver, if it's in `host_vars/fileserver/samba.yml`

Not covered: machines that aren't in the inventory.
Home Assistant has its own accounts, made by `playbooks/haos.yml` with the
same username ([docs/HAOS.md](HAOS.md)).

## Set it up

```sh
scripts/apply.sh                       # makes user/philng/password in Bitwarden
source scripts/load-secrets.sh && cd ansible
VIA_LAN=1 ansible-playbook playbooks/users.yml --check --diff
VIA_LAN=1 ansible-playbook playbooks/users.yml
```

What it does on each machine:
- makes `philng` (or keeps the existing account, its UID and files), with
  a bash shell (zsh on the Fedora VM, which machine-setup sets up) and the
  `sudo` group (`wheel` on Fedora)
- sets its password from Bitwarden. sudo asks for it unless you set
  `admin_user_sudo_nopasswd: true` (the Fedora CoreOS VM does, in
  `host_vars/fedora/sudo.yml`, because machine-setup re-applies itself there
  every 30 minutes with no terminal to type a password into)
- writes `~philng/.ssh/authorized_keys` with exactly the keys on
  https://github.com/philng.keys plus `admin_user_extra_keys`
- on the Proxmox host, adds `philng@pam` to the web UI as Administrator
  (turn off with `admin_user_pve_admin: false`). It uses the same password.

Nothing changes if GitHub can't be reached or lists no keys.

Read the password with
`bws secret list | jq -r '.[] | select(.key=="user/philng/password") .value'`.
Rotate it with `credential_rotation = { admin-user = 1 }`, then
`scripts/apply.sh` and `users.yml` again.

## Turning off root SSH in the guests (optional)

Do this once `ssh philng@<guest>` works and `sudo -v` takes your password.

1. For each VM, set `ansible_user: philng` in `inventory/hosts.yml` so
   Ansible logs in as you. Add `--ask-become-pass` to runs, or set
   `admin_user_sudo_nopasswd: true`. Containers need nothing: Ansible
   reaches them through the Proxmox host.
2. Set `root_ssh_in_guests: false` in `group_vars/all/users.yml`.
3. Run `users.yml` again. For each VM it first checks that Ansible logs in
   as philng and that `ssh philng@<vm>` works with a key from your
   ssh-agent. If either check fails, nothing changes.

The Proxmox host keeps root SSH with a key only: Proxmox itself and this
repo's access to the containers use it. A container can always be reached
with `pct enter <id>` on the host, and every machine has the Proxmox
console.

Set `root_ssh_in_guests: true` and run `users.yml` to turn root SSH back on.

## Who owns the shared files

The shared files belong to ID 1000 inside the fileserver, so your login
there gets ID 1000 (`host_vars/fileserver/users.yml`) and every file shows
as yours. Your login is in the `nas_shares` group the files belong to, so
adding another person later is just group membership. On the Proxmox node
the same files show as `nas:nas_shares` (the container's IDs shifted by
100000); those two names are labels on the node, not logins.
