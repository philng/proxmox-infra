# Network isolation

Goal: nothing on Proxmox (the node, LXCs, VMs) can reach your home computers,
and guests can't reach each other unless something needs it. There are three
layers, each covering a different path:

| Path | Layer | Status |
|---|---|---|
| Over Tailscale | Tailnet policy (`tofu/tailscale.tf`) | **In code.** Default deny; `tag:homelab` is never a source. |
| Guest → home LAN | Proxmox firewall now; UniFi VLAN + zone firewall later | **In code**, off until you enable it. UniFi lives in its own project. |
| Guest → guest | Proxmox firewall | **In code**, off until you enable it. |

## Tailscale (done in code)

`tofu/tailscale.tf` owns the whole tailnet policy:
- You can reach your own devices and the homelab on the listed ports.
- Only you can use Tailscale SSH into the homelab (`root`, `autogroup:nonroot`).
- No rule has `tag:homelab` as a source, so tagged machines can't open
  connections to your devices or to each other over Tailscale.
- Tailscale rejects any update that breaks the policy's `tests` block, which
  checks exactly these promises.

Setup: create the OAuth trust credential described in
[TAILSCALE.md](TAILSCALE.md) (policy file, DNS and auth key scopes); `scripts/setup-bitwarden.sh` stores
it in Bitwarden.
`scripts/setup-bitwarden.sh` reads your Tailscale login from the Tailscale
app, asks you to confirm it, and saves it to `.env` as
`TF_VAR_tailscale_owner` (out of git). The policy only lets that login in, so
tofu won't write the policy without it, and `scripts/doctor.sh` checks it.

**The first apply replaces your current policy.** Anything you added in the
admin console that isn't here will be removed.

## Proxmox firewall (in code, off by default)

`ansible/playbooks/firewall.yml`, configured in
`ansible/inventory/group_vars/all/firewall.yml`:

- **Each guest:** inbound DROP, except the ports it serves, and only from the
  home LAN. Outbound to the home LAN DROP, except the router and listed
  hosts (e.g. HAOS → Lutron bridge). So guests can't reach each other or
  your computers, even before there's a VLAN.
- **The node:** everything on `tailscale0` (the tailnet policy decides), plus
  SSH, the web UI and SPICE from the home LAN.
- The node's rules are written **before** the datacenter firewall is turned
  on, the rules are compiled as a check, and the playbook reconnects at the
  end to prove you can still log in.

To turn it on:
1. Check `home_lan_cidrs` (lan.yml), `home_lan_gateway`, the VMIDs, the Lutron IP and
   each guest's ports in `firewall.yml`.
2. Make sure each guest's NIC has `firewall = true` (HAOS does already;
   imported guests get it from `guests.tf.example`), then apply tofu.
3. Set `proxmox_firewall_enabled: true` and run
   `ansible-playbook playbooks/firewall.yml` from a machine on the home LAN.
   If something goes wrong, the physical console still works, and
   `pve-firewall stop` turns it off.

## Networks (UniFi decides; the server follows)

UniFi puts the node's switch port on the server network, untagged, and hands
the guests their addresses. The repo only knows three things
(`ansible/inventory/group_vars/all/lan.yml`):

| Setting | Value | Used for |
|---|---|---|
| `node_lan_address` | `192.168.50.10/24` | The node's fixed address on vmbr0 |
| `lan_gateway` | `192.168.50.1` | The node's gateway, and AdGuard's lookups for `home.arpa` |
| `home_lan_cidrs` | `192.168.10.0/24` | Your trusted network: the only one Samba (and the firewall, once on) lets in |

Every guest gets its address from UniFi by DHCP. Their MACs are fixed in
`tofu/`, so a reservation in UniFi keeps each address the same;
`scripts/hosts.sh` lists the MACs and current addresses. Point each
network's DHCP DNS server at AdGuard's reserved address.

**Moving the server to another network.** Change `node_lan_address` and
`lan_gateway`, merge, then run `scripts/move-node-network.sh --check` and
`scripts/move-node-network.sh`. It moves the node, then you change the
switch port in UniFi; once the node reaches the new gateway it restarts the
guests so they pick up their new reservations. If the new gateway never
answers, the node goes back to its old address by itself after 20 minutes.
Don't run `scripts/apply.sh` between merging and the move: it would switch
the containers to DHCP on the old network early.

Each guest's VLAN tag is `guest_vlans` in `lan.yml` (fileserver, AdGuard and
Fedora on 50, Home Assistant on 20); tofu reads it, and vmbr0 is VLAN-aware.

### What UniFi needs to match

| Item | Value assumed here |
|---|---|
| Switch port to the node | Untagged = server network (192.168.50.0/24) |
| DHCP reservations | Each guest's MAC (`scripts/hosts.sh`) |
| DNS | Each network's DHCP DNS = AdGuard's address; allow trusted → AdGuard 53 |
| Server network → internet | Allow |
| Trusted → server network | Allow 80 and 8123 (HAOS), 53 TCP/UDP plus 80/443/3000 (AdGuard), 445 (fileserver: SMB), 22, 8006 (Proxmox) |
| HAOS → Lutron bridge | Allow TCP 23, 8081, 8083 to the bridge's IP |
| HAOS ↔ trusted discovery | mDNS (UDP 5353) reflector, for HomeKit, Cast and other discovered devices |

If any of these change in UniFi, update `lan.yml` and `firewall.yml` to match.

**The fileserver is for your trusted network only.** SMB is reachable from
`home_lan_cidrs` and nowhere else:
- The tailnet policy grants no SMB/NFS ports, refuses them in
  `homelab_ports`, and its tests prove you can't reach 139, 445, 111 or
  2049 over Tailscale.
- Samba's `hosts allow` may only name the networks in
  `ansible/inventory/host_vars/fileserver/network.yml`; `app-config.yml`
  refuses to push anything else (docs/APP-CONFIG.md).
- The Proxmox firewall (when on) only accepts those ports from the home LAN.
- Your router must not port-forward 139, 445, 111 or 2049. Nothing in this
  repo can check that; look in UniFi under port forwarding.

## Local names (UniFi)

Every machine gets a name under `home.arpa`, the domain reserved for home
networks: `dangerface.home.arpa`, `fileserver.home.arpa`,
`adguard.home.arpa` and so on. The name is the Proxmox name, lowercased.

```sh
scripts/hosts.sh     # read-only: prints the table and writes dns/hosts.json
```

It asks the Proxmox API for the node and every guest and records the name,
FQDN, IP, MAC, VMID and where the IP came from (`static` in Proxmox, `dhcp`
for what a running guest has now, `agent` for a VM's guest agent, `none`
for a stopped guest). `dns/hosts.json` stays out of git (it lists your
devices' addresses); run the script again whenever you need it. The UniFi
setup reads it:

1. **Domain:** set the Domain Name to `home.arpa` on every home network
   (Settings > Networks > each network, the ones in
   `group_vars/all/lan.yml`). A device on a network without it can't use the
   short name (`smb://fileserver`); `fileserver.home.arpa` still works.
   Bonjour names (`fileserver.local`) don't cross from one network to
   another unless UniFi's Multicast DNS is on for both.
2. **DHCP reservations:** for each `dhcp` host, give the client with that
   MAC a fixed IP, so the address stops moving.
3. **DNS records:** one A record per host, `fqdn` → `ip`, in UniFi's local
   DNS records (where they live in the menus depends on your UniFi Network
   version; recent versions keep them with the Policy Engine settings).

AdGuard sends `*.home.arpa` and reverse lookups for the LAN to the gateway
(`[/home.arpa/]192.168.50.1` and private reverse DNS). `app-config.yml`
enforces that on every push, from `ansible/inventory/group_vars/all/dns.yml`,
so the names work whether a device asks AdGuard or the gateway. Run
`scripts/hosts.sh` again after adding a guest or changing an address.
