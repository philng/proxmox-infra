# Your login: one name everywhere

`admin_user` in `ansible/inventory/group_vars/all/users.yml` (default
`philng`) is your login on:

- the Proxmox host (shell, sudo) and the Proxmox web UI (`philng@pam`,
  Administrator role)
- every container and VM in `ansible/inventory/hosts.yml`
- Tailscale SSH (`ssh philng@<machine>` from your devices)
- the AdGuard dashboard login name
- Samba on the fileserver, if it's in `host_vars/fileserver/samba.yml`

Not covered: machines that aren't in the inventory, such as hermesagent.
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

## Moving the file shares from nas to philng

The shared files belong to ID 1000, which was the `nas` account. Files store
the number, not the name, so `users.yml` renames nas to philng on the
fileserver (`host_vars/fileserver/users.yml`): every file then shows philng
and nothing is re-owned or changes permissions. The old philng account
(ID 1001) goes; its home folder is kept as `/home/philng.uid1001`. nas's
Samba login goes and philng's stays, and nas moves to `samba_users_absent`
in your `samba.yml`. philng stays in the `nas_shares` group the files
belong to, so adding another person later is just group membership.

1. **Make sure philng's Samba login works** (you connect as philng today).
2. **Preview, then run** (Samba restarts, so your Mac reconnects):
   ```sh
   source scripts/load-secrets.sh && cd ansible
   ansible-playbook playbooks/users.yml --limit fileserver --check --diff
   ansible-playbook playbooks/users.yml --limit fileserver --diff
   ```
   The preview says "Would rename nas (ID 1000) to philng".
3. **Check from your Mac.** In Finder, press Cmd-K and connect to
   `smb://fileserver.home.arpa/<share>` (or the LAN IP) as philng. Make and
   delete a file. Save the philng login on any other device that used nas.

Running it again does nothing. On a rebuilt container philng is simply
created with ID 1000.
