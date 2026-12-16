# Tailscale: the primary way in

Everything goes over Tailscale by default: you, Ansible (MagicDNS names in the
inventory) and tofu (`PROXMOX_VE_ENDPOINT` and `proxmox_ssh_address`). LAN SSH
with your GitHub keys stays on as the fallback for when Tailscale is down.

| | Primary | Fallback |
|---|---|---|
| You | `ssh root@pve` (Tailscale SSH; sshd with your key once [hardened](#hardening-the-node)) | `ssh root@192.168.1.200` (GitHub key) |
| Ansible | default | `VIA_LAN=1 ansible-playbook ...` |
| tofu | `pve.<tailnet>.ts.net` | set `PROXMOX_VE_ENDPOINT` and `TF_VAR_proxmox_ssh_address` to the LAN IP |
| Web UI | `https://pve.<tailnet>.ts.net:8006` | `https://192.168.1.200:8006` |

Tailscale SSH only takes over port 22 on the Tailscale address. Regular sshd
keeps listening on the LAN with key-only logins.

## One-time setup in the Tailscale admin console

Only one thing is manual: the OAuth credential tofu uses. Everything else
(the policy, MagicDNS, the `tag:homelab` auth key) is made by tofu.
Tailscale calls OAuth clients **trust credentials** now
([docs](https://tailscale.com/docs/reference/trust-credentials)).

0. **Create the tag first.** The credential has to be tied to `tag:homelab`,
   and the console only offers tags that exist in the policy. In *Access
   controls*, add this to the policy file and save (tofu replaces the whole
   policy later anyway):
   ```json
   "tagOwners": { "tag:homelab": ["autogroup:admin"] },
   ```
1. *Settings → Trust credentials*
   (<https://login.tailscale.com/admin/settings/trust-credentials>), add a
   new credential of type **OAuth**, and give it **Write** on:
   - **Policy file** (also tick whatever it requires, e.g. Devices core
     read and posture attributes)
   - **DNS**
   - **Auth keys**, with tag `tag:homelab`

   Copy the client ID and secret; the secret is shown once.
2. `scripts/setup-bitwarden.sh` asks for the client ID and secret and stores
   them in Bitwarden. It also reads your tailnet name from the Tailscale app
   on your computer and saves it, with the Proxmox URL, in `.env`
   (`TAILSCALE_TAILNET`; it stays out of git).
3. Apply tofu (`scripts/apply.sh`). The
   policy is created first, then MagicDNS is turned on and a reusable,
   pre-approved `tag:homelab` auth key is stored in Bitwarden as
   `tailscale/auth-key`. The key lasts 90 days. Tagged machines never
   expire, and the next apply after the key expires makes a new one.

If you'd rather keep the client to the policy scope only, set
`tailscale_manage_keys_and_dns = false`, turn on MagicDNS yourself, and store
an auth key as `tailscale/auth-key` by hand.

## Joining the machines

```sh
source scripts/load-secrets.sh
cd ansible
VIA_LAN=1 ansible-playbook playbooks/tailscale.yml   # first time, over LAN
ansible-playbook playbooks/proxmox-host.yml          # from now on: Tailscale
```

- **The Proxmox node**: installed with Tailscale's official script and
  joined with `--ssh`, or without it once [hardened](#hardening-the-node).
- **The Fedora CoreOS VM**: Tailscale comes with machine-setup's image;
  `playbooks/fedora.yml` (and `tailscale.yml`) joins it with `--ssh`.
- **LXCs**: Tailscale needs `/dev/net/tun`. The playbook adds it on the node
  with `pct set <vmid> --devN /dev/net/tun` and restarts the container once
  (set `tailscale_allow_lxc_restart: false` to restart it yourself). This
  needs root on the node, so it's done by Ansible rather than tofu: the API
  token can't pass devices through.
- **Home Assistant OS**: install the official *Tailscale* add-on from the
  add-on store and log in there. HAOS doesn't allow installing Tailscale from
  outside, so this step is manual.

## When Tailscale is down

1. `ssh root@<LAN IP>` with a key you have on GitHub (or the extra list).
2. Ansible: `VIA_LAN=1 ansible-playbook ...`
3. tofu and the scripts: `scripts/setup-bitwarden.sh --node 192.168.1.200`
   (switch back with `--node pve.<tailnet>.ts.net`)
4. Web UI: `https://192.168.1.200:8006`, root@pam with `pve/root-password`.

## Hardening the node

Off by default. Once on, the node is the one machine on the tailnet that
being signed in as you isn't enough to reach:

- **tofu retags the node `tag:pve`.** Only the devices named in `.env`
  reach it: SSH (22) from `TF_VAR_tailscale_pve_ssh_devices`, the web UI
  (8006) from `TF_VAR_tailscale_pve_web_devices`. The homelab can't reach
  it at all (a policy test checks this).
- **Ansible turns Tailscale SSH off on the node.** Tailscale SSH skips
  `authorized_keys`, so with it on, any device the policy lets in gets root.
  Off, logins over the tailnet go through sshd with your key, like on the
  LAN. The playbook refuses to switch it off while root has no key.
- **New devices need your approval** in the admin console, and your own
  devices sign in again every 90 days (tagged machines don't expire).
- The Claude admin VM stays off the tailnet and reaches the node over the
  LAN ([CLAUDE-ADMIN.md](CLAUDE-ADMIN.md)).

The device names are home-specific, so they live in `.env`.
`scripts/setup-bitwarden.sh` starts both lists with this computer's name and
prints your phones' names; add the phone that taps *Unlock Claude*:

```sh
scripts/env-set.sh TF_VAR_tailscale_pve_ssh_devices "my-mac,my-iphone"
```

### Turning it on

1. **Manual, once:** a new OAuth credential (*Settings → Trust credentials*),
   since a credential can't gain scopes later. Give it **Write** on
   everything the current one has, plus **Devices core** with tags
   `tag:homelab` and `tag:pve`, **Auth keys** with both tags, and
   **Feature settings**. The console only offers `tag:pve` once it's in the
   policy, so apply tofu once first: it adds the tag before anything uses it.
2. `scripts/setup-bitwarden.sh --replace-tailscale-oauth` stores it. Then
   delete the old credential in the console.
3. `scripts/env-set.sh TF_VAR_tailscale_harden true`
4. `scripts/dry-run.sh`, then `scripts/apply.sh` (tofu: tag, grants, device
   approval, key expiry).
5. `ansible-playbook playbooks/proxmox-host.yml` (Tailscale SSH off). Run
   it from a device in the SSH list, or with `VIA_LAN=1`.

If you get locked out, the LAN way in (above) still works.
Turning it off again: `scripts/env-set.sh TF_VAR_tailscale_harden false`,
apply, and run the playbook. tofu then stops managing the tag and the
tailnet settings but leaves them as they are; the node gets
`tag:homelab` back when it next joins, or set it in the console.
