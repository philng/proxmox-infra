#!/usr/bin/env bash
# Copies tofu's state to Google Drive with drive-backup (docs/BACKUPS.md), so
# it isn't only on this computer. The state is already encrypted by tofu
# (tofu/versions.tf), and drive-backup encrypts it again before upload.
# scripts/apply.sh runs this after every apply. Safe to re-run: a state that
# hasn't changed since the last copy from this computer isn't uploaded again.
#
#   scripts/backup-state.sh          # upload if changed
#   scripts/backup-state.sh --force  # upload anyway
#
# On Drive (folder Backups/proxmox-infra): tofu-state/<UTC time>.tfstate and
# tofu-state/latest.tfstate. Restore: docs/BACKUPS.md.
#
# Uses your own bws-kit login (the one drive-backup setup used), not this
# repo's token, which can't see the drive-backup project.
set -euo pipefail

force=0
case ${1:-} in
  "") ;;
  --force) force=1 ;;
  -h | --help) sed -n '2,15p' "$0"; exit 0 ;;
  *) echo "unknown option: $1" >&2; exit 2 ;;
esac

repo="$(cd "$(dirname "$0")/.." && pwd)"
state="$repo/tofu/terraform.tfstate"
export PATH="$PATH:$HOME/.local/bin"
[[ -s "$state" ]] || { echo "No tofu state yet; nothing to back up."; exit 0; }
command -v drive-backup >/dev/null || { echo "drive-backup not found. Run scripts/bootstrap.sh." >&2; exit 1; }

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
mark="$HOME/.config/proxmox-infra/state-backup.sha256"
sum=$(sha256 "$state")
if ((!force)) && [[ "$(cat "$mark" 2>/dev/null || true)" == "$sum" ]]; then
  echo "tofu state unchanged since the last copy to Google Drive."
  exit 0
fi

# Your own bws-kit login, not this repo's (.env) token.
unset BWS_KIT_SERVICE BWS_KIT_ENV_FILE BWS_ACCESS_TOKEN BWS_PROJECT_ID BWS_SERVER_URL
export DRIVE_BACKUP_FOLDER=Backups/proxmox-infra
stamp=$(date -u +%Y%m%dT%H%M%SZ)
drive-backup put "$state" "tofu-state/$stamp.tfstate"
drive-backup cp "tofu-state/$stamp.tfstate" tofu-state/latest.tfstate
mkdir -p "$(dirname "$mark")"
printf '%s\n' "$sum" >"$mark"
