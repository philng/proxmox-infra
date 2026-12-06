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

The VM runs the image sideout's own repo builds, tests and publishes on every
merge to its main branch (`ghcr.io/philng/sideout-autoregister:latest`).
Podman auto-update checks for a newer one every 15 minutes, and when there is
one it pulls it and restarts the service. `./sideout` and the service file
come out of the same image, so `~/Projects/sideout-autoregister` holds the
image's copy of them plus your `.env` and `data/`; it isn't a git clone.

`playbooks/fedora.yml` sets this up: it logs Podman in to ghcr.io with
`machine-setup/ghcr-token` (the same read-only token the VM's OS image uses),
unpacks the image's files, installs the service with `AutoUpdate=registry`
and moves `podman-auto-update.timer` from daily to every 15 minutes. Nothing
else is needed.

```sh
systemctl --user list-timers podman-auto-update.timer   # next check
journalctl --user -u podman-auto-update -n 20           # what it updated
```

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

`playbooks/fedora.yml` already unpacks `./sideout` from the image. Its setup
signs in to Google and CourtReserve in a browser, so that part can't be
automated. Forward its ports from your Mac and run it:

```sh
ssh -L 6080:localhost:6080 -L 6081:localhost:6081 -L 8085:localhost:8085 philng@fedora-coreos.home.arpa
cd ~/Projects/sideout-autoregister && ./sideout setup
```

The dashboard is then at http://localhost:6081 on your Mac while that SSH
session is open. Run `fedora.yml` again afterwards so the service is set up
for auto-update.
