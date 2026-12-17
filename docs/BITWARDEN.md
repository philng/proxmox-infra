# Secrets: Bitwarden Secrets Manager

Bitwarden is the only secrets store. The only secret on disk is one
machine-account access token in `.env` (git-ignored). Everything else is
read from, or written to, one Secrets Manager project. The scripts go
through [bws-kit](https://github.com/philng/bws-kit) (installed by
`scripts/bootstrap.sh`, pinned in `ansible/inventory/group_vars/all/tools.yml`),
with `BWS_KIT_SERVICE=proxmox-infra` and `BWS_KIT_ENV_FILE=.env` so this
repo's token stays apart from any other bws-kit login of yours. Handy by hand:
`bws-kit keys -p proxmox-infra` (names only) and
`bws-kit get <key> -p proxmox-infra`.

| Secret (key) | Who creates it | Used by |
|---|---|---|
| `proxmox/api-token` | you, once | tofu (bpg provider) |
| `tofu/state-passphrase` | you, once | encrypts tofu state and plans |
| `tailscale/oauth-client-id`, `-secret` | you, via setup-bitwarden.sh | tofu (tailnet policy, DNS, auth key) |
| `tailscale/auth-key` | tofu | Ansible joins machines to the tailnet |
| `guest/<name>/password` | tofu | root password inside each guest |
| `guest/<name>/ssh-private-key`, `ssh-public-key` | tofu | per-guest SSH login |
| `pve/root-password` | tofu | root@pam on the node (web UI, console) |
| `haos/owner-password` | tofu | Home Assistant owner login (`playbooks/haos.yml`) |
| `haos/user/<name>/password` | tofu | extra Home Assistant logins (`haos_users`) |
| `haos/home-location` | you, optional, via setup-bitwarden.sh | Home Assistant's map position |
| `haos/api-token` | you, optional, via setup-bitwarden.sh | only if the owner was made by hand |
| `machine-setup/ghcr-token` | you, via setup-bitwarden.sh | GitHub read:packages token for the Fedora CoreOS VM's private images: machine-setup's and sideout-autoregister's |
| `haos/backup-encryption-key` | you, via setup-bitwarden.sh | restoring Home Assistant backups |
| `tandoor/admin-password`, `db-password`, `secret-key` | tofu | Tandoor Recipes login, its database and Django key (`playbooks/tandoor.yml`) |
| `speediance/email`, `speediance/password` | you, via setup-bitwarden.sh (or workout-setup.sh) | speediance-mcp's Speediance sign-in on the workout container ([WORKOUT.md](WORKOUT.md)) |
| `speediance/coaching-import` | workout-setup.sh, from the GM Manager export | coaching memory `playbooks/workout.yml` imports into speediance-mcp |
| `tandoor/fdc-api-key` | you, optional, via setup-bitwarden.sh | USDA FoodData Central lookups in Tandoor ([TANDOOR.md](TANDOOR.md)) |
| `bitwarden/vault-client-id`, `-secret` | you, via setup-bitwarden.sh | your personal API key, for `scripts/vault-logins.sh` |

## One-time setup

**By hand in the Bitwarden web app (about 5 minutes).** Bitwarden has no API
for these:

1. **Turn on Secrets Manager.** Secrets Manager lives in an organization. If
   you don't have one, create a free organization in the web vault
   (*New organization → Free*). Then open the organization's *Billing →
   Subscription* page and add **Secrets Manager (Free)**. The free plan
   allows 3 machine accounts and 3 projects, which is plenty here.
2. **Create a machine account.** Use the product switcher to open Secrets
   Manager, then *Machine accounts → New*, name it `homelab-infra` (this repo and
   unifi-infra share it, see below). On
   *Access tokens*, create a token (no expiry, or a long one) and copy it.
   It's shown once.

**Everything else is scripted:**

```sh
scripts/bootstrap.sh            # tools, then the Bitwarden step below
# or on its own:
scripts/setup-bitwarden.sh      # add --eu for bitwarden.eu accounts
```

`setup-bitwarden.sh` runs `bws-kit login --project proxmox-infra`, which
asks for the access token (or a new one, when Bitwarden refuses the saved
one), creates the `proxmox-infra` project (a machine account gets access to
projects it creates) and saves both in `.env` (mode 600). It asks for the
node's address (its LAN IP until it's on Tailscale), checks it against the
Proxmox API and saves it in `.env` too. It saves the organization ID, generates `tofu/state-passphrase`, creates the read-only
Proxmox token on the node over SSH and stores it as `proxmox/api-token`. If
key login to the node doesn't work yet, it copies your SSH key there first
(creating `~/.ssh/id_ed25519` if you have none), asking for the node's root
password once, and reminds you to add the key to GitHub for the host
baseline. It then asks for the Tailscale OAuth client
and fills in your tailnet name. Enter skips any secret. Re-run the
script to add skipped ones: it never overwrites an existing secret.
`--node <address>` switches the node address later, e.g. to Tailscale.

**If it stops with `404 Resource not found`:** Bitwarden returns that when
the machine account lacks access. In Secrets Manager open *Projects →
proxmox-infra → Machine accounts* and give your machine account **Can read,
write** (create the project there first if it doesn't exist), then re-run.

**`tofu/state-passphrase` is also kept in your own vault**, as the secure
note "proxmox-infra recovery keys" that `scripts/vault-logins.sh` writes: if
you lose it, the state is unreadable.

tofu needs `proxmox/api-token` and both `tailscale/oauth-*` secrets before
any plan, `scripts/adopt-guests.sh` included. Check it all with:

```sh
source scripts/load-secrets.sh
scripts/tofu-init.sh && (cd tofu && tofu plan)
```

## One machine account for both repos

This repo and [unifi-infra](https://github.com/philng/unifi-infra) share one
machine account, `homelab-infra`, and one token. The projects stay apart
(`proxmox-infra`, `unifi-infra`, `drive-backup`); the account has *Can read,
write* on all three. The Claude admin VM's window token (`proxmox-infra-claude`,
[CLAUDE-ADMIN.md](CLAUDE-ADMIN.md)) stays on `proxmox-infra` alone, so an
open window never reaches UniFi's secrets.

**Once, in the web app** (Bitwarden has no API for project access): Secrets
Manager > *Projects → unifi-infra → Machine accounts*, add `homelab-infra`
with **Can read, write**. The same for `drive-backup`, if it isn't there.

It was called `proxmox-infra` before it was shared. To rename it: *Machine
accounts → proxmox-infra → Config*, name `homelab-infra`, *Save*. Its access tokens
and project access stay as they are, so nothing on your computer changes.

**Then, on your computer:**

```sh
scripts/share-bitwarden-token.sh --check   # what would change; changes nothing
scripts/share-bitwarden-token.sh           # asks before each switch
```

`setup-bitwarden.sh` runs it too, wherever unifi-infra is set up. It checks
that the token in `.env` sees all three projects (or prints the web step
above and stops), then makes the other bws-kit logins on this computer use
the same token: unifi-infra's (its Keychain entry, which `bin/bws-creds`
reads) and your own default one (`drive-backup-setup.sh`,
`backup-state.sh`). Each switch is checked against that login's project. A
re-run changes nothing.

When it says everything uses the shared account and unifi-infra's
`mise run plan` works, delete the old **unifi-infra** machine account in the
web app (*Machine accounts → unifi-infra → Delete*). That frees one of the
free plan's three machine-account slots.

**What sharing costs:** the token in `.env` now reads UniFi's secrets too,
and `playbooks/tandoor.yml` and `playbooks/workout.yml` copy it into CT 102
and CT 103 for their Drive backups ([BACKUPS.md](BACKUPS.md)). Those
containers already hold a token that reads everything in `proxmox-infra`.

## Every session

```sh
source scripts/load-secrets.sh
```

## Browser logins in your vault

`scripts/vault-logins.sh` (`bws-kit vault-sync` with this repo's config)
copies the logins you use in a browser from Secrets Manager into your own
Bitwarden vault (Password Manager), as Login items with URL and username in
a **Homelab** folder, so the browser extension fills them in. It also keeps
a secure note there, **proxmox-infra recovery keys**, holding
`tofu/state-passphrase`. Secrets Manager stays the source of truth: run it
again after rotating a password. `setup-bitwarden.sh` offers to run it
whenever something changed since the last copy on your computer.

| Item | Username | URL | From |
|---|---|---|---|
| Proxmox web UI | `philng` (realm: Linux PAM) | `https://192.0.2.10:8006` | `user/philng/password` |
| Home Assistant | `philng` | `http://homeassistant.local` | `haos/owner-password` |
| AdGuard Home | `philng` | `http://adguard.home.arpa` | `adguard/admin-password` |
| Tandoor Recipes | `philng` | `http://tandoor.home.arpa` | `tandoor/admin-password` |

The list is `scripts/vault-logins.json`; the username follows `admin_user`
and the Proxmox address follows `pve_lan`. Only LAN addresses are listed,
no Tailscale names. root@pam is left out on purpose (break-glass only:
read `pve/root-password` with `bws-kit get` when you need it). Samba and SSH aren't
browser logins.

**Once:** in the web vault open *Settings → Security → Keys → View API
key*, then store `client_id` and `client_secret` (in the repo, on your
computer):

```sh
scripts/setup-bitwarden.sh      # asks for both; Enter skips anything already done
```

**Each time** (in the repo, on your computer):

```sh
scripts/vault-logins.sh --check       # what would change; changes nothing
scripts/vault-logins.sh               # asks for your master password
scripts/vault-logins.sh --is-current  # exit 0 if nothing changed (doesn't open the vault)
```

It logs in with the API key, asks for your master password to unlock the
vault (Bitwarden has no way around that; `BW_PASSWORD` in your shell skips
the prompt), creates the folder if needed, then creates or updates each
item and reports `created`, `updated` (with what changed) or `unchanged`.
Passwords are never printed. Anything else you add to an item, such as a
TOTP or another field, is kept. The bw CLI keeps its own login in
`~/.config/proxmox-infra/bw-cli/`, apart from any `bw` login of yours, and
locks the vault when it's done. Items it manages carry a `managed-by:
proxmox-infra` field; when one's entry leaves `vault-logins.json`, the next
run asks before moving it to the trash.

## Rotating passwords and SSH keys

Credentials are generated by tofu, saved to Bitwarden **first**, and then set
on the machines by an on-demand playbook. Nothing rotates on its own.

1. Bump the counter for what you want to rotate, in `tofu/terraform.tfvars`:
   ```hcl
   credential_rotation = {
     fileserver = 1   # next time: 2
     adguard    = 1
     fedora     = 1
     pve-root   = 1   # root@pam on the node
   }
   ```
   The first apply creates credentials for everything, so you only bump these
   later.
2. Save the new values to Bitwarden:
   ```sh
   scripts/check-plan.sh && (cd tofu && tofu apply safe.tfplan)
   ```
3. Set them on the machines:
   ```sh
   cd ansible
   ansible-playbook playbooks/rotate-credentials.yml              # all
   ansible-playbook playbooks/rotate-credentials.yml -l adguard   # one
   ```

What the playbook does:
- **LXCs** (fileserver, adguard) are reached *through the node* with
  `pct exec` (`community.proxmox.proxmox_pct_remote`). That means a mistake
  in a container's SSH config can never lock you out of it. It sets root's
  password, adds the guest's own SSH key next to the existing ones, and turns
  off password SSH. Containers need `python3` installed.
- **The Fedora VM** is reached over SSH as your own login (machine-setup's
  image turns root SSH off), with sudo, and gets the same treatment.
- **The Proxmox node:** the play connects with password auth turned off, so
  it can't even start unless your SSH key works. Then it applies the
  break-glass key list (below), makes SSH key-only, and sets root@pam's
  password. The web UI and console use that password, so log in with the
  new one from Bitwarden (`pve/root-password`).

`ansible-playbook playbooks/ssh-keys.yml` saves each guest's private key to
`~/.ssh/proxmox-infra/<guest>` for your own use.

The existing LXCs aren't recreated: changing a container's initial password
in tofu would replace the container, which the guardrails block. That's why
rotation goes through Ansible.

## Break-glass SSH

Root's `authorized_keys` on the node comes from **GitHub**: Ansible fetches
`https://github.com/philng.keys` and makes the file match exactly those keys,
plus `root_extra_authorized_keys` in
`ansible/inventory/group_vars/proxmox/ssh.yml`, plus the node's own key
(Proxmox needs it). **To add or remove a key, change it in GitHub →
Settings → SSH and GPG keys** and re-run
`ansible-playbook playbooks/proxmox-host.yml --tags ssh`.

Recommended keys, all independent of each other:
1. **Your laptop key** (`~/.ssh/id_ed25519.pub`), added on GitHub.
2. **A Bitwarden SSH-agent key**, added on GitHub. In the Bitwarden desktop
   app, create an *SSH key* item and turn on *Settings → SSH agent*. It
   then works from any computer where you can unlock Bitwarden.
3. **Optional hardware key** (`ssh-keygen -t ed25519-sk` with a YubiKey),
   kept offline. Put it in `root_extra_authorized_keys` if you'd rather not
   have it on GitHub.

Regular sshd keeps running on the LAN with key-only logins, so this works
even when Tailscale is down.

The playbook fails safe. It doesn't touch the file if:
- GitHub can't be reached or returns no keys
- fewer than two keys would be allowed
- none of the keys in your ssh-agent would be allowed (lockout check)

The previous file is kept as a timestamped backup next to it.

## Recovery

| Problem | Way back in |
|---|---|
| Lost or broken SSH key | Another key on GitHub (or the extra list). Remove the lost key on GitHub and re-run the playbook. Or log in to the web UI as root@pam with `pve/root-password`, open *Shell*, and fix `/root/.ssh/authorized_keys`. |
| Root password doesn't work | Log in with SSH (key). Run `passwd`, then save the new password to `pve/root-password` in Bitwarden. |
| No SSH and no password | Physical console (keyboard + screen). Log in as root with `pve/root-password`. |
| Bitwarden unavailable as well | Physical console: reboot, press `e` in GRUB, add `init=/bin/bash` to the `linux` line, boot, run `mount -o remount,rw /` then `passwd`, then reboot. |
| A guest won't accept its password | From the node: `pct enter <vmid>` then `passwd` (LXC), or the VM's console in the UI. |
| Lost the state passphrase | State can't be decrypted. Re-import the guests into fresh state with `scripts/adopt-guests.sh` (it reuses guests.tf); the guests themselves are unaffected. |
