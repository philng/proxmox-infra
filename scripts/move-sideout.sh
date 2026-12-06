#!/usr/bin/env bash
# Move sideout-autoregister (github.com/philng/sideout-autoregister, a
# rootless Podman watcher) from one machine to another over SSH, keeping its
# settings and logins: the project folder (.env, data/ with the Google token,
# OAuth client and browser logins), its Podman secrets and its service file.
# Runs on this computer; both machines need your SSH login. Safe to re-run:
# each run copies the source again and leaves one copy watching.
#
#   scripts/move-sideout.sh philng@<old machine> philng@fedora-coreos.home.arpa
#
# 1. Stops the watcher on the source, so the two never run at once.
# 2. Copies ~/Projects/sideout-autoregister and the sideout_* Podman secrets
#    (piped machine to machine, never printed or written here).
# 3. Turns the source's service off for good (renames its service file to
#    sideout.container.moved; rename it back to undo). Nothing is deleted
#    on the source.
# 4. On the target: keeps the user's services running after logout
#    (loginctl enable-linger), builds the image, installs the service and
#    starts it. If Google access has lapsed, run ./sideout auth there.
# Secrets never pass through this script's output.
set -euo pipefail

case ${1:-} in -h | --help | "") sed -n '2,20p' "$0"; exit 0 ;; esac
src=$1
dst=${2:?usage: scripts/move-sideout.sh <user@source> <user@target>}
dir=Projects/sideout-autoregister
unit=.config/containers/systemd/sideout.container
ssh_opts=(-o BatchMode=yes -o StrictHostKeyChecking=accept-new)
step() { printf '\n==> %s\n' "$*"; }
# shellcheck disable=SC2029  # the commands are meant to run on the remote side
on() { local h=$1; shift; ssh "${ssh_opts[@]}" "$h" "$@"; }

step "Checking both machines"
on "$src" "test -f ~/$dir/sideout" || { echo "No ~/$dir on $src" >&2; exit 1; }
on "$dst" "command -v podman >/dev/null" || { echo "No podman on $dst" >&2; exit 1; }
# Same home folder on both, so the service file's paths stay right. Compared
# after resolving links: on Fedora CoreOS /home is a link to /var/home.
# shellcheck disable=SC2016  # $HOME of the remote user
src_home=$(on "$src" 'echo $HOME')
on "$dst" "[ \"\$(readlink -f $src_home)\" = \"\$(readlink -f \$HOME)\" ]" ||
  { echo "Home folders differ between $src and $dst; use the same user name." >&2; exit 1; }

step "Stopping the watcher on $src"
on "$src" "systemctl --user stop sideout 2>/dev/null || true"

step "Copying ~/$dir"
on "$dst" "mkdir -p ~/Projects"
on "$src" "tar -C ~/Projects -cf - sideout-autoregister" | on "$dst" "tar -C ~/Projects -xpf -"
on "$dst" "chmod 700 ~/$dir/data; chmod 600 ~/$dir/.env"

step "Copying the Podman secrets"
for name in $(on "$src" "podman secret ls --format '{{.Name}}' | grep '^sideout_' || true"); do
  on "$dst" "podman secret rm $name >/dev/null 2>&1 || true"
  on "$src" "podman secret inspect --showsecret --format '{{.SecretData}}' $name" |
    on "$dst" "podman secret create $name - >/dev/null"
  echo "  $name"
done

step "Turning the watcher off on $src for good"
on "$src" "if [ -f ~/$unit ]; then mv ~/$unit ~/$unit.moved; systemctl --user daemon-reload; fi"

step "Building and starting it on $dst"
on "$dst" "sudo -n loginctl enable-linger \$(id -un) 2>/dev/null || loginctl enable-linger"
on "$dst" "podman build -q -t sideout ~/$dir >/dev/null"
on "$dst" "mkdir -p ~/.config/containers/systemd"
on "$src" "cat ~/$unit.moved" | on "$dst" "cat > ~/$unit"
on "$dst" "systemctl --user daemon-reload && systemctl --user restart sideout"
sleep 30
if on "$dst" "systemctl --user is-active --quiet sideout" &&
  ! on "$dst" "journalctl --user -u sideout --since -35s --no-pager -q | grep -q 'Failed with result'"; then
  echo "Done. It runs on $dst now. Logs: ssh $dst ~/$dir/sideout logs"
else
  echo "Copied, but the watcher on $dst keeps stopping. See why with:" >&2
  echo "  ssh $dst journalctl --user -u sideout -n 30 --no-pager" >&2
  echo "'invalid_grant' there means Google access lapsed: ssh -L 8085:localhost:8085 $dst," >&2
  echo "then ~/$dir/sideout auth, and ~/$dir/sideout restart." >&2
  exit 1
fi
