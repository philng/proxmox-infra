# Backups to Google Drive (drive-backup)

Off-server copies go to your own Google Drive through
[drive-backup](https://github.com/philng/drive-backup): each file is
encrypted on the machine before upload (rclone crypt), so Google only stores
ciphertext. The keys and the Drive sign-in live in the Bitwarden Secrets
Manager project `drive-backup`, read through
[bws-kit](https://github.com/philng/bws-kit). No host keeps an
`rclone.conf` or a key on disk.

| What | From | Drive folder | Kept there |
|---|---|---|---|
| Tandoor's nightly database dump and photos | CT 102, `tandoor-backup.timer` (03:30) | `Backups/tandoor` | 60 days (`tandoor_drive_keep_days`) |
| tofu's state (already encrypted by tofu) | your computer, after each `scripts/apply.sh` (`scripts/backup-state.sh`) | `Backups/proxmox-infra/tofu-state` | every version, plus `latest.tfstate` |

The local copies stay as they were (14 days in `/var/backups/tandoor`); the
Drive copy is on top of them.

## One-time setup

**On your own computer**, once for all your machines (drive-backup's
README, *One-time setup*). `scripts/bootstrap.sh` already installed
`drive-backup`. In the repo:

```sh
scripts/drive-backup-setup.sh
```

It runs `bws-kit login` and `drive-backup setup` with your own bws-kit login
rather than this repo's `.env` token (it ignores a `BWS_ACCESS_TOKEN` left in
your shell), from your home folder, with the repo's pinned `bw` for the
vault step. For the token, use a machine account that can create projects
(the `proxmox-infra` one is fine).

It creates the `drive-backup` project and its encryption keys, signs in to
Google Drive (a browser opens), checks everything, and offers to copy the
keys into your vault as a note ("drive-backup recovery keys"). Without that
note, losing the Secrets Manager project makes the backups unreadable.

**By hand in the Bitwarden web app (about 2 minutes).** Bitwarden has no API
for machine accounts:

1. Secrets Manager → *Machine accounts → New*, name it `drive-backup-hosts`.
2. On its *Projects* tab, add `drive-backup` with **Can read** only.
3. On *Access tokens*, create a token and copy it.

**Then, in this repo:**

```sh
scripts/setup-bitwarden.sh      # paste the token at drive-backup/reader-token
scripts/apply.sh                # tofu writes the secret's ID for Ansible
cd ansible && ansible-playbook playbooks/tandoor.yml
```

The playbook installs bws-kit and drive-backup inside the container (pinned
in `ansible/inventory/group_vars/all/tools.yml`, checked by SHA-256), saves
the read-only token in `/root/.config/drive-backup/bws.env` (mode 600), and
turns the Drive copy on in `tandoor-backup`. Until the token is in
Bitwarden, the playbook still works and backups stay local.

Check it from the container (`pct enter 102`):

```sh
BWS_KIT_SERVICE=drive-backup DRIVE_BACKUP_FOLDER=Backups/tandoor drive-backup check
```

## Restoring tofu's state from Drive

On your computer, in the repo, if `tofu/terraform.tfstate` is lost:

```sh
cd ~ && DRIVE_BACKUP_FOLDER=Backups/proxmox-infra drive-backup get tofu-state/latest.tfstate "$OLDPWD/tofu/terraform.tfstate"
```

It still needs `tofu/state-passphrase` (Bitwarden, or the "proxmox-infra
recovery keys" note in your vault).

## Restoring Tandoor from Drive

Inside the container (`pct enter 102`):

```sh
export BWS_KIT_SERVICE=drive-backup DRIVE_BACKUP_FOLDER=Backups/tandoor
drive-backup ls                                              # pick a date
drive-backup get tandoor-db-<date>.dump /var/backups/tandoor/tandoor-db-<date>.dump
drive-backup get tandoor-media-<date>.tar.gz /var/backups/tandoor/tandoor-media-<date>.tar.gz
```

Then restore as in [TANDOOR.md](TANDOOR.md#backups).

## If something breaks

| Problem | Fix |
|---|---|
| `invalid_grant` (Drive sign-in expired or revoked) | On your computer: `cd ~ && drive-backup signin` |
| `bws-kit: Bitwarden refused the access token` on your computer right after `bws-kit login` worked | An old `BWS_ACCESS_TOKEN` in your shell wins over the saved one: `unset BWS_ACCESS_TOKEN`, and remove it from `~/.zshrc` if it's there |
| `Bitwarden refused the access token` in the container | Create a new token for `drive-backup-hosts`, then `bws-kit put drive-backup/reader-token --ask Token --hidden -p proxmox-infra` in the repo and re-run `playbooks/tandoor.yml` |
| The Secrets Manager project `drive-backup` is lost | drive-backup's README, *Recovery*: the keys are in your vault's "drive-backup recovery keys" note |
