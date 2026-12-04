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

## Moving it from another machine

Copies the folder, the Podman secrets and the service file over SSH, turns the
old copy off (nothing deleted there), then builds and starts it on the VM.
Safe to re-run.

```sh
scripts/move-sideout.sh philng@<old machine> philng@192.168.50.22
```

If Google access has lapsed (the log says `invalid_grant`), sign in again from
your Mac, then restart it:

```sh
ssh -L 8085:localhost:8085 philng@192.168.50.22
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
ssh -L 6080:localhost:6080 -L 6081:localhost:6081 -L 8085:localhost:8085 philng@192.168.50.22
gh auth login                                    # the repo is private
git clone https://github.com/philng/sideout-autoregister ~/Projects/sideout-autoregister
cd ~/Projects/sideout-autoregister && ./sideout setup
```

The dashboard is then at http://localhost:6081 on your Mac while that SSH
session is open.
