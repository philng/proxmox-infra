#!/usr/bin/env bash
# One-time drive-backup setup on your computer (docs/BACKUPS.md). Safe to
# re-run: drive-backup setup only creates what's missing.
#
#   scripts/drive-backup-setup.sh        # add --eu for bitwarden.eu accounts
#
# Runs with your own bws-kit login, not this repo's .env token: it drops the
# repo's BWS_KIT_* settings and any BWS_ACCESS_TOKEN your shell still has,
# then runs `bws-kit login` (asks for a token only if none works) and
# `drive-backup setup` (creates the drive-backup project and keys, signs in to
# Google Drive in your browser, and offers to copy the keys into your vault).
# The vault copy uses the bw CLI pinned in this repo's mise.toml.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck disable=SC1091 # scripts/lib/ask.sh
. "$repo/scripts/lib/ask.sh"
bw=$(cd "$repo" && mise which bw 2>/dev/null) \
  || { echo "bw not found. Run scripts/bootstrap.sh first." >&2; exit 1; }
bw_dir=$(dirname "$bw")
export PATH="$bw_dir:$PATH:$HOME/.local/bin"
for t in bws-kit drive-backup; do
  command -v "$t" >/dev/null || { echo "$t not found. Run scripts/bootstrap.sh first." >&2; exit 1; }
done

unset BWS_KIT_SERVICE BWS_KIT_ENV_FILE BWS_ACCESS_TOKEN BWS_PROJECT_ID BWS_SERVER_URL
# This computer's Drive folder: where scripts/backup-state.sh puts tofu's
# state. drive-backup setup's check writes a small test file there.
export DRIVE_BACKUP_FOLDER=Backups/proxmox-infra
ask_person "drive-backup setup (a Bitwarden token and a Google sign-in, if they aren't saved yet)"
cd "$HOME"
bws-kit login "$@"
drive-backup setup
