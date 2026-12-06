# sideout-autoregister on the Fedora CoreOS VM

[sideout-autoregister](https://github.com/philng/sideout-autoregister) (private)
signs you up for CourtReserve events. It runs as a rootless Podman container
under your login on the Fedora CoreOS VM, from `~/Projects/sideout-autoregister`.

`playbooks/fedora.yml` prepares the VM for it: your services keep running
while you're logged out (`loginctl enable-linger`), and its page is served on
your tailnet only (`tailscale serve`, never Funnel) at
`https://fedora-coreos.<tailnet>.ts.net/`. sideout itself only lets in the
Tailscale login named by `DASHBOARD_USERS` in its `.env` (set once by its
`./sideout remote on`). Its settings and logins
(`.env`, `data/`, two Podman secrets) are secrets, so they never go in this repo.

## Updates

Every 5 minutes a timer on the VM, run by your login, fetches sideout's
repo. Only when `origin/main` has moved does it run `./sideout deploy`:
`git pull`, rebuild the image, refresh the service file, restart. A fetch
with nothing new is a tiny request, well within anything GitHub limits.
`playbooks/fedora.yml` installs it (`sideout-update.timer`, script in
`ansible/files/sideout-update.sh`).

The clone fetches over SSH with a read-only deploy key that tofu makes and
keeps in Bitwarden (`sideout/deploy-key`), so a rebuilt VM gets the same key.
GitHub has to be told about it once, by hand: when the key isn't accepted
yet, `fedora.yml` prints the public key and the link
(`https://github.com/philng/sideout-autoregister/settings/keys/new`). Paste
it there with *Allow write access* off, then run the playbook again.

```sh
systemctl --user list-timers sideout-update.timer   # when it runs next
journalctl --user -u sideout-update -n 20           # what it did
```

If you commit on the VM itself so the clone can't fast-forward, the update
fails and says so in that log until you sort the clone out.

## Moving it from another machine

Copies the folder, the Podman secrets and the service file over SSH, turns the
old copy off (nothing deleted there), then builds and starts it on the VM.
Safe to re-run.

```sh
scripts/move-sideout.sh philng@<old machine> philng@fedora-coreos.home.arpa
```

If Google access has lapsed (the log says `invalid_grant`), sign in again from
your Mac, then restart it:

```sh
ssh -L 8085:localhost:8085 philng@fedora-coreos.home.arpa
~/Projects/sideout-autoregister/sideout auth      # open the link it prints on your Mac
~/Projects/sideout-autoregister/sideout restart
```

To stop Google sign-ins expiring every 7 days, publish the OAuth app: Google
Cloud Console, project `sideout`, *Google Auth Platform → Audience →
Publish app*.

## Fresh install (manual, once)

Its setup signs in to Google and CourtReserve in a browser, so it can't be
automated. Forward its ports from your Mac and follow its README:

```sh
ssh -L 6080:localhost:6080 -L 6081:localhost:6081 -L 8085:localhost:8085 philng@fedora-coreos.home.arpa
gh auth login                                    # the repo is private
git clone https://github.com/philng/sideout-autoregister ~/Projects/sideout-autoregister
cd ~/Projects/sideout-autoregister && ./sideout setup
```

The dashboard is then at http://localhost:6081 on your Mac while that SSH
session is open.
