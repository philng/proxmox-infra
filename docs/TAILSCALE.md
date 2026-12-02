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

1. **Turn on MagicDNS** (*DNS* page) and note your tailnet name, e.g.
   `tail1234.ts.net`. Put it in
   `ansible/inventory/group_vars/all/tailscale.yml` (`tailscale_tailnet`) and
   in `.env` (`PROXMOX_VE_ENDPOINT`).
2. **Add the tag and SSH rules** in *Access controls* (policy file). Merge
   these into what's there and replace `you@example.com` with your login:
   ```jsonc
   {
     "tagOwners": {
       "tag:homelab": ["you@example.com"]
     },
     "grants": [
       // You can reach everything in the homelab
       { "src": ["you@example.com"], "dst": ["tag:homelab"], "ip": ["*"] }
     ],
     "ssh": [
       {
         // "accept" (not "check") so Ansible isn't stopped by browser re-auth
         "action": "accept",
         "src": ["you@example.com"],
         "dst": ["tag:homelab"],
         "users": ["root", "autogroup:nonroot"]
       }
     ]
   }
   ```
   If your policy still uses `acls` instead of `grants`, the equivalent is
   `{ "action": "accept", "src": ["you@example.com"], "dst": ["tag:homelab:*"] }`.
3. **Create an auth key** (*Settings → Keys → Generate auth key*):
   reusable, pre-approved, tagged `tag:homelab`. Machines with a tag don't
   have key expiry, and the auth key is only needed to join, so it can expire
   later without breaking anything.
4. **Store it in Bitwarden** as `tailscale/auth-key` in the `proxmox-infra`
   project, then re-run `tofu apply` so Ansible learns its ID.

## Joining the machines

```sh
source scripts/load-secrets.sh
cd ansible
VIA_LAN=1 ansible-playbook playbooks/tailscale.yml   # first time, over LAN
ansible-playbook playbooks/proxmox-host.yml          # from now on: Tailscale
```

- **The Proxmox node** and **the Fedora VM**: installed with Tailscale's
  official script and joined with `--ssh`.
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
3. tofu: `export PROXMOX_VE_ENDPOINT=https://192.168.1.10:8006/ TF_VAR_proxmox_ssh_address=192.168.1.10`
4. Web UI: `https://192.168.1.10:8006`, root@pam with `pve/root-password`.
