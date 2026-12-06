#!/usr/bin/env bash
# Installed by proxmox-infra (playbooks/fedora.yml) as ~/.local/bin/sideout-update
# and run every 5 minutes by sideout-update.timer, as you.
#
# Fetches sideout-autoregister's main branch. Only when it has commits this
# clone doesn't have yet does it fast-forward and run the new ./sideout
# deploy: rebuild the image, refresh the service file, restart. Otherwise it
# does nothing. Fetches with the clone's settings (the deploy key fedora.yml
# sets up). A clone that can't fast-forward fails here, in the journal.
set -euo pipefail
dir=${1:?usage: sideout-update <sideout-autoregister folder>}
cd "$dir"
git fetch --quiet origin main
if git merge-base --is-ancestor FETCH_HEAD HEAD; then
  exit 0 # nothing new
fi
echo "main moved to $(git log -1 --format='%h %s' FETCH_HEAD); deploying"
git merge --ff-only --quiet FETCH_HEAD
exec ./sideout deploy
