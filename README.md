# proxmox-infra

Infrastructure for my Proxmox homelab: the node and its guests
(fileserver, AdGuard, Fedora server). App config for the Fedora server lives
in its own repo; this repo only owns the *machine*.

```
tofu/      VM/LXC definitions (OpenTofu + bpg/proxmox provider)
ansible/   Proxmox host baseline and guest-level basics
```

## One-time setup

1. **API token** – In Proxmox: Datacenter → Permissions
   - Users → add `tofu@pve`
   - API Tokens → add token `automation` for `tofu@pve`
     (untick *Privilege Separation* to keep it simple, or give the token its own role)
   - Permissions → give `tofu@pve` the `PVEAdmin` role on `/`
     (narrow this later if you want)
2. `cp .env.example .env` and paste the token, then load it:
   `set -a; source .env; set +a`
3. `cd tofu && tofu init`

## Adopting the existing guests

Follow the steps at the top of `tofu/imports.tf`. The key rule:
**never apply until `tofu plan` shows no changes to the existing guests.**

## Everyday use

```sh
cd tofu
tofu plan     # see what would change
tofu apply    # make it so

cd ../ansible
ansible-playbook playbooks/proxmox-host.yml
```

## Not in Git

`.env`, `*.tfstate`, `ansible/inventory/hosts.yml`. Back up the state file
(or enable encryption in `tofu/versions.tf` and store it somewhere safe).
