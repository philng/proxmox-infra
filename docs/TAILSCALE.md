# Tailscale: the primary way in

Everything goes over Tailscale by default: you, Ansible (MagicDNS names in the
inventory) and tofu (`PROXMOX_VE_ENDPOINT` and `proxmox_ssh_address`). LAN SSH
with your GitHub keys stays on as the fallback for when Tailscale is down.

| | Primary | Fallback |
|---|---|---|
| You | `ssh root@pve` (Tailscale SSH) | `ssh root@192.168.1.10` (GitHub key) |
| Ansible | default | `VIA_LAN=1 ansible-playbook ...` |
| tofu | `pve.<tailnet>.ts.net` | set `PROXMOX_VE_ENDPOINT` and `TF_VAR_proxmox_ssh_address` to the LAN IP |
| Web UI | `https://pve.<tailnet>.ts.net:8006` | `https://192.168.1.10:8006` |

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
   on your computer and writes it to
   `ansible/inventory/group_vars/all/tailscale.yml` (commit that) and the
   Proxmox URL in `.env`.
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
  joined with `--ssh`.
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
3. tofu and the scripts: `scripts/setup-bitwarden.sh --node 192.168.1.10`
   (switch back with `--node pve.<tailnet>.ts.net`)
4. Web UI: `https://192.168.1.10:8006`, root@pam with `pve/root-password`.
