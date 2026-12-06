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

## Updates after every merge

A self-hosted GitHub Actions runner on the VM, run by your login,
redeploys sideout after each merge to its main branch. sideout's
`.github/workflows/deploy.yml` runs `./sideout deploy` on it: `git pull`,
rebuild the image, refresh the service file, restart. The job runs on the VM,
not on GitHub's machines, and there's no image registry.

`playbooks/fedora.yml` installs, registers and starts the runner
(`ansible/tasks/github-runner.yml`, settings in
`group_vars/all/fedora.yml`). It needs one token in Bitwarden, made by hand
once:

1. Make a fine-grained token at
   <https://github.com/settings/personal-access-tokens/new>. Repository access:
   only `philng/sideout-autoregister`. Permissions: **Administration: Read and
   write**, which GitHub requires for handing out runner registration tokens.
   Nothing else.
2. Run `scripts/setup-bitwarden.sh` and paste it when it asks for
   `github/runner-token`, then `scripts/apply.sh` (it writes the ID for
   Ansible), then `ansible-playbook playbooks/fedora.yml`.

The token stays on your Mac's side. The VM keeps only the runner's own
credentials, and a re-run registers the runner again if it has been removed
on GitHub. When the token expires, make a new one and replace it in Bitwarden;
the runner itself keeps working until it needs registering again.

Check it under the repo's *Settings → Actions → Runners* (it's named
`fedora-coreos`) or on the VM with `systemctl --user status github-runner`.
To redeploy without a merge, run the workflow by hand from the repo's
*Actions* tab.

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
