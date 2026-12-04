#!/usr/bin/env bash
# List the Proxmox node and every guest with a stable name, FQDN, IP and MAC,
# for local DNS records and DHCP reservations in UniFi. Read-only: it only
# asks the Proxmox API (the tofu token in Bitwarden) and changes nothing.
#
#   scripts/hosts.sh            # print a table and write dns/hosts.json
#   scripts/hosts.sh --print    # print only
#
# Names are the Proxmox names, lowercased; the domain is local_domain from
# ansible/inventory/group_vars/all/dns.yml (home.arpa, the name reserved for
# home networks, RFC 8375), or LOCAL_DOMAIN if set.
# dns/hosts.json (git-ignored: it lists your devices' addresses) format
# (stable, sorted by name; no timestamps, so a diff only
# shows real changes):
#   {"domain": "home.arpa",
#    "hosts": [{"name": "fileserver", "fqdn": "fileserver.home.arpa",
#               "ip": "192.168.1.20", "mac": "BC:24:11:00:00:01",
#               "kind": "lxc", "vmid": 100, "ip_source": "static"}, ...]}
# kind: node | lxc | vm. ip_source: static (set in Proxmox), dhcp (what the
# running guest has now; reserve it in UniFi to keep it), agent (VM guest
# agent), or none (stopped guest or no agent; ip is null).
set -euo pipefail

write=1
case ${1:-} in
  --print) write=0 ;;
  "") ;;
  -h | --help) sed -n '2,21p' "$0"; exit 0 ;;
  *) echo "unknown option: $1" >&2; exit 2 ;;
esac

repo="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -z "${PROXMOX_VE_ENDPOINT:-}" || -z "${BWS_ACCESS_TOKEN:-}" ]]; then
  # shellcheck disable=SC1091
  source "$repo/scripts/load-secrets.sh" >/dev/null
fi
# Same domain Ansible uses (group_vars/all/dns.yml), unless LOCAL_DOMAIN is set.
domain=${LOCAL_DOMAIN:-$(sed -n 's/^local_domain: *//p' "$repo/ansible/inventory/group_vars/all/dns.yml" 2>/dev/null)}
domain=${domain:-home.arpa}
endpoint=${PROXMOX_VE_ENDPOINT%/}
token=$(bws secret list --output json | jq -r '[.[] | select(.key == "proxmox/api-token")][0].value // empty')
[[ -n "$token" ]] || { echo "proxmox/api-token not found in Bitwarden" >&2; exit 1; }
curl_k=()
[[ "${PROXMOX_VE_INSECURE:-false}" == true ]] && curl_k=(-k)
api() { curl -fsS --connect-timeout 5 ${curl_k[@]+"${curl_k[@]}"} -H "Authorization: PVEAPIToken=$token" "$endpoint/api2/json/$1" | jq '.data'; }

# Pull "key=value" out of a Proxmox netN string: kv "<net0>" hwaddr
kv() { tr ',' '\n' <<<"$1" | sed -n "s/^$2=//p" | head -1; }

records=()
add() { # name kind vmid ip mac source
  records+=("$(jq -cn --arg n "$1" --arg d "$domain" --arg k "$2" --arg id "$3" --arg ip "$4" --arg mac "$5" --arg s "$6" \
    '{name: ($n | ascii_downcase), fqdn: (($n | ascii_downcase) + "." + $d),
      ip: (if $ip == "" then null else $ip end), mac: (if $mac == "" then null else ($mac | ascii_upcase) end),
      kind: $k, vmid: (if $id == "" then null else ($id | tonumber) end), ip_source: $s}')")
}

# The node(s): the address on the vmbr0 bridge.
for node in $(api nodes | jq -r '.[].node'); do
  ip=$(api "nodes/$node/network" | jq -r '[.[] | select(.iface == "vmbr0") | .address // empty][0] // empty')
  add "$node" node "" "$ip" "" "$([[ -n "$ip" ]] && echo static || echo none)"
done

# Guests.
while IFS=$'\t' read -r vmid name node type status; do
  conf=$(api "nodes/$node/$type/$vmid/config")
  net0=$(jq -r '.net0 // empty' <<<"$conf")
  ip="" mac="" src=none
  if [[ "$type" == lxc ]]; then
    mac=$(kv "$net0" hwaddr)
    cfg_ip=$(kv "$net0" ip)
    if [[ -n "$cfg_ip" && "$cfg_ip" != dhcp && "$cfg_ip" != manual ]]; then
      ip=${cfg_ip%/*} src=static
    elif [[ "$status" == running ]]; then
      ip=$(api "nodes/$node/lxc/$vmid/interfaces" 2>/dev/null \
        | jq -r '[.[]? | select(.name != "lo") | .inet // empty][0] // empty' | cut -d/ -f1 || true)
      [[ -n "$ip" ]] && src=dhcp
    fi
  else
    # First NIC is "model=MAC,bridge=..."; the MAC is the first value.
    mac=$(cut -d, -f1 <<<"$net0" | cut -d= -f2)
    cfg_ip=$(jq -r '.ipconfig0 // empty' <<<"$conf" | tr ',' '\n' | sed -n 's/^ip=//p')
    if [[ -n "$cfg_ip" && "$cfg_ip" != dhcp ]]; then
      ip=${cfg_ip%/*} src=static
    elif [[ "$status" == running ]]; then
      ip=$(api "nodes/$node/qemu/$vmid/agent/network-get-interfaces" 2>/dev/null \
        | jq -r --arg m "$mac" '[.result[]? | select((."hardware-address" // "" | ascii_upcase) == ($m | ascii_upcase))
            | ."ip-addresses"[]? | select(."ip-address-type" == "ipv4") | ."ip-address"][0] // empty' || true)
      [[ -n "$ip" ]] && src=agent
    fi
  fi
  add "$name" "$( [[ "$type" == lxc ]] && echo lxc || echo vm)" "$vmid" "$ip" "$mac" "$src"
done < <(api 'cluster/resources?type=vm' | jq -r '.[] | [.vmid, .name, .node, .type, .status] | @tsv')
unset token

json=$(printf '%s\n' "${records[@]}" | jq -s --arg d "$domain" '{domain: $d, hosts: (sort_by(.name))}')

jq -r '["NAME", "FQDN", "IP", "MAC", "KIND", "IP FROM"], (.hosts[] | [.name, .fqdn, (.ip // "-"), (.mac // "-"), .kind, .ip_source]) | @tsv' <<<"$json" \
  | if command -v column >/dev/null; then column -t -s $'\t'; else cat; fi

dups=$(jq -r '.hosts | group_by(.name)[] | select(length > 1) | .[0].name' <<<"$json")
[[ -z "$dups" ]] || echo "WARNING: more than one host is named: $(tr '\n' ' ' <<<"$dups"). Rename one in Proxmox." >&2
jq -e '[.hosts[] | select(.ip_source == "dhcp")] | length > 0' <<<"$json" >/dev/null \
  && echo "Note: 'dhcp' addresses can change. Reserve them in UniFi with the MAC shown." >&2

if ((write)); then
  mkdir -p "$repo/dns"
  printf '%s\n' "$json" >"$repo/dns/hosts.json"
  echo "Wrote dns/hosts.json (commit it; the UniFi config reads it)."
fi
