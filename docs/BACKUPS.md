# Backups to Google Drive (drive-backup)

Off-server copies go to your own Google Drive through
[drive-backup](https://github.com/philng/drive-backup): each file is
encrypted before upload (rclone crypt), so Google only stores ciphertext.
The keys and the Drive sign-in live in the Bitwarden Secrets Manager project
`drive-backup`, read through [bws-kit](https://github.com/philng/bws-kit).
No `rclone.conf` or key is kept on disk.

| What | From | When | Drive folder | Kept there |
|---|---|---|---|---|
| Tandoor's newest database dump and photos | CT 102, `tandoor-drive-copy.timer` | Sundays 04:30 (`tandoor_drive_schedule`) | `Backups/tandoor` | 60 days (`tandoor_drive_keep_days`) |
| The workout coach's newest coaching memory | CT 103, `workout-drive-copy.timer` | Sundays 04:45 (`workout_drive_schedule`) | `Backups/workout` | 120 days (`workout_drive_keep_days`) |
| tofu's state (already encrypted by tofu) | your computer, `scripts/backup-state.sh` | after each `scripts/apply.sh`, if it changed | `Backups/proxmox-infra/tofu-state` | every version, plus `latest.tfstate` |

Tandoor's nightly local backups stay as they were (14 days in
`/var/backups/tandoor`, [TANDOOR.md](TANDOOR.md#backups)); the weekly job
copies the newest of them. On Drive, file names stay readable (each shows as
`<name>.bin`); only the contents are encrypted.

**One token.** Everything uses this repo's Bitwarden access token, the one
in `.env`. `playbooks/tandoor.yml` copies it into the container
(`/root/.config/drive-backup/bws.env`, mode 600). When it expires or you
replace it: `scripts/setup-bitwarden.sh` (asks for the new one), then
`playbooks/tandoor.yml` so the container gets it too. Until then the weekly
copy fails with that fix in its log (`systemctl status tandoor-drive-copy`).

## One-time setup

On your computer, in the repo:

```sh
scripts/drive-backup-setup.sh
```

It runs `bws-kit login` and `drive-backup setup` from your home folder
(ignoring any `BWS_ACCESS_TOKEN` left in your shell), with the repo's pinned
`bw` for the vault step. Give it the same token as `.env`. It creates the
`drive-backup` project and its encryption keys, signs in to Google Drive (a
browser opens), checks everything, and offers to copy the keys into your
vault as a note ("drive-backup recovery keys"). Without that note, losing
the Secrets Manager project makes the backups unreadable. Re-running it is
safe: it only creates what's missing.

Then turn on Tandoor's weekly copy:

```sh
source scripts/load-secrets.sh
cd ansible && ansible-playbook playbooks/tandoor.yml
```

It installs bws-kit and drive-backup inside the container (pinned in
`ansible/inventory/group_vars/all/tools.yml`, checked by SHA-256), copies the
token, and starts `tandoor-drive-copy.timer`. To copy right away (inside
the container, `pct enter 102`): `systemctl start tandoor-drive-copy`.

## Restoring

**Tandoor**, inside the container (`pct enter 102`):

```sh
export BWS_KIT_SERVICE=drive-backup DRIVE_BACKUP_FOLDER=Backups/tandoor
drive-backup ls                                              # pick a date
drive-backup get tandoor-db-<date>.dump /var/backups/tandoor/tandoor-db-<date>.dump
drive-backup get tandoor-media-<date>.tar.gz /var/backups/tandoor/tandoor-media-<date>.tar.gz
```

Then restore as in [TANDOOR.md](TANDOOR.md#backups).

**tofu's state**, if `tofu/terraform.tfstate` is lost, in the repo:

```sh
repo=$PWD; (cd ~ && DRIVE_BACKUP_FOLDER=Backups/proxmox-infra drive-backup get tofu-state/latest.tfstate "$repo/tofu/terraform.tfstate")
```

It still needs `tofu/state-passphrase` (Bitwarden, or the "proxmox-infra
recovery keys" note in your vault).

## If something breaks

| Problem | Fix |
|---|---|
| `Bitwarden refused the access token` | It expired or was replaced: `scripts/setup-bitwarden.sh`, then `playbooks/tandoor.yml`. On your computer, `scripts/drive-backup-setup.sh` asks for it too |
| `invalid_grant` (Drive sign-in expired or revoked) | `cd ~ && drive-backup signin` |
| The Secrets Manager project `drive-backup` is lost | drive-backup's README, *Recovery*: the keys are in your vault's "drive-backup recovery keys" note |
