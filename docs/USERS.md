# Your login: one name everywhere

`admin_user` in `ansible/inventory/group_vars/all/users.yml` (default
`philng`) is your login on:

- the Proxmox host (shell, sudo) and the Proxmox web UI (`philng@pam`,
  Administrator role)
- every container and VM in `ansible/inventory/hosts.yml`
- Tailscale SSH (`ssh philng@<machine>` from your devices)
- the AdGuard dashboard login name
- Samba on the fileserver, if it's in `host_vars/fileserver/samba.yml`

Not covered: Home Assistant OS (it has its own accounts, made during
onboarding) and machines that aren't in the inventory, such as hermesagent.

## Set it up

```sh
scripts/apply.sh                       # makes user/philng/password in Bitwarden
source scripts/load-secrets.sh && cd ansible
VIA_LAN=1 ansible-playbook playbooks/users.yml --check --diff
VIA_LAN=1 ansible-playbook playbooks/users.yml
```

What it does on each machine:
- makes `philng` (or keeps the existing account, its UID and files), with
  a bash shell and the `sudo` group (`wheel` on Fedora)
- sets its password from Bitwarden. sudo asks for it unless you set
  `admin_user_sudo_nopasswd: true`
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

The fileserver already has a `philng` account, so its files and UID stay.

1. **Add philng to Samba, and keep nas for now.** In
   `ansible/inventory/host_vars/fileserver/samba.yml`:
   ```yaml
   samba_users:
     - nas
     - philng
   ```
   Then run `scripts/apply.sh`, which makes `samba/philng/password` in
   Bitwarden.
2. **Let philng into the shares.** In `ansible/files/apps/fileserver/smb.conf`,
   add `philng` wherever `nas` is named (`valid users`, `write list`, and
   similar). For example, `valid users = nas` becomes
   `valid users = nas philng`.
3. **Leave the files alone.** Nothing to do: every share already reads and
   writes as the account that owns the files (`force user = nas`,
   `force group = nas_shares`, from `host_vars/fileserver/share-owner.yml`),
   so philng can write and nothing gets re-owned.
4. **Push, and give philng its Bitwarden password in Samba:**
   ```sh
   cd ansible
   VIA_LAN=1 ansible-playbook playbooks/app-config.yml --limit fileserver --check --diff -e '{"samba_reset_users": ["philng"]}'
   VIA_LAN=1 ansible-playbook playbooks/app-config.yml --limit fileserver --diff -e '{"samba_reset_users": ["philng"]}'
   ```
   Leave out the `-e ...` if you'd rather keep philng's current Samba password.
5. **Check from your Mac.** In Finder, press Cmd-K and connect to
   `smb://fileserver.home.arpa/<share>` (or the LAN IP) as `philng`. Open a
   file, then make and delete one. Do the same on any other device that
   used nas, and save the new login there.
6. **Remove nas** once everything works as philng. In smb.conf, take `nas`
   out of the share lines (`valid users` and similar). `force user = nas`
   stays: it's the Linux account that owns the files. In `samba.yml`, move nas to the removal list:
   ```yaml
   samba_users:
     - philng
   samba_users_absent:
     - nas
   ```
   Then run the preview and the push from step 4 without the `-e`. The
   preview says "Would remove the Samba login for nas". Only the Samba login
   goes. The Linux account and the files stay.
