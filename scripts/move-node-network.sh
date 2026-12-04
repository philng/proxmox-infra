#!/usr/bin/env bash
# Move the Proxmox node and its guests to the network in
# ansible/inventory/group_vars/all/lan.yml (node_lan_address, lan_gateway),
# for when UniFi moves the node's switch port to another network. Runs on
# this computer; reaches the node with PVE_SSH from .env. Safe to re-run:
# once the node has the new address and the guests use DHCP it does nothing.
#
#   scripts/move-node-network.sh --check   # show what would change, change nothing
#   scripts/move-node-network.sh           # do it (asks first)
#
# What happens:
# 1. A helper is copied to the node and started there on its own, so it
#    carries on when this computer loses the connection.
# 2. It backs up /etc/network/interfaces, /etc/hosts and /etc/resolv.conf,
#    gives vmbr0 the new address and gateway, and reloads the network. The
#    node goes offline until the switch port is on the new network.
# 3. You change the switch port in UniFi. As soon as the node can reach the
#    new gateway, the containers are switched to DHCP (as tofu/guests.tf
#    says) and every running guest restarts, so each gets its new address
#    from UniFi's reservations.
# 4. If the node can't reach the new gateway within --wait minutes (default
#    20), it puts the old files back and returns to the old address on its
#    own. Nothing on the guests has changed at that point.
# The helper's log is /root/move-node-network.log on the node; the backups
# are in /root/move-node-network.<time>/.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
check=0
wait_min=20
while [[ $# -gt 0 ]]; do
  case $1 in
    --check) check=1 ;;
    --wait) wait_min=${2:?--wait needs minutes}; shift ;;
    -h | --help) sed -n '2,26p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
[[ "$wait_min" =~ ^[0-9]+$ && "$wait_min" -ge 5 ]] || { echo "--wait must be 5 minutes or more" >&2; exit 2; }

lan="$repo/ansible/inventory/group_vars/all/lan.yml"
new_addr=$(sed -n -E 's/^node_lan_address:[[:space:]]*"?([0-9./]+)"?.*/\1/p' "$lan")
new_gw=$(sed -n -E 's/^lan_gateway:[[:space:]]*"?([0-9.]+)"?.*/\1/p' "$lan")
[[ "$new_addr" =~ ^[0-9]+(\.[0-9]+){3}/[0-9]+$ ]] || { echo "node_lan_address in $lan must look like 192.168.50.10/24" >&2; exit 1; }
[[ "$new_gw" =~ ^[0-9]+(\.[0-9]+){3}$ ]] || { echo "lan_gateway in $lan must be an address" >&2; exit 1; }
new_ip=${new_addr%/*}

pve_ssh=${PVE_SSH:-$("$repo/scripts/env-set.sh" PVE_SSH 2>/dev/null || true)}
[[ -n "$pve_ssh" ]] || { echo "Set PVE_SSH (e.g. root@192.168.1.10) or run scripts/setup-bitwarden.sh" >&2; exit 1; }
ssh_opts=(-o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new)
step() { printf '\n==> %s\n' "$*"; }

# The helper that runs on the node. Arguments: new address/prefix, new
# gateway, seconds to wait, and "check" for a report only.
helper=$(cat <<'NODE'
#!/bin/bash
set -euo pipefail
new_addr=$1 new_gw=$2 wait_s=$3 mode=${4:-run}
ifaces=/etc/network/interfaces
stanza() { awk -v k="$1" '/^iface vmbr0 /{f=1; next} /^(iface|auto|source) /{f=0} f && $1 == k {print $2; exit}' "$ifaces"; }
cur_addr=$(stanza address)
cur_gw=$(stanza gateway)
[[ -n "$cur_addr" ]] || { echo "No address on vmbr0 in $ifaces; change it by hand." >&2; exit 1; }
# Containers whose net0 still has a fixed address.
static_cts=()
for ct in $(pct list | awk 'NR > 1 {print $1}'); do
  net0=$(pct config "$ct" | sed -n 's/^net0: //p')
  [[ "$net0" == *ip=* && "$net0" != *ip=dhcp* ]] && static_cts+=("$ct")
done

node_done=0
[[ "$cur_addr" == "$new_addr" && "$cur_gw" == "$new_gw" ]] && node_done=1
if [[ $mode == check ]]; then
  if (( node_done )); then echo "Node: already $new_addr via $new_gw."
  else echo "Node: vmbr0 $cur_addr via ${cur_gw:-none} -> $new_addr via $new_gw (/etc/network/interfaces, /etc/hosts, /etc/resolv.conf)."; fi
  if (( ${#static_cts[@]} )); then echo "Containers switched to DHCP after the move: ${static_cts[*]}"
  else echo "Containers: all on DHCP already."; fi
  for ct in $(pct list | awk 'NR > 1 {print $1}'); do
    pct config "$ct" | sed -n "s/^\(nameserver\|searchdomain\): /CT $ct keeps its own DNS setting: /p"
  done
  echo "Guests restarted after the move: $(pct list | awk 'NR > 1 && $2 == "running" {printf "CT %s ", $1}')$(qm list | awk 'NR > 1 && $3 == "running" {printf "VM %s ", $1}')"
  exit 0
fi

log=/root/move-node-network.log
exec >>"$log" 2>&1
echo "=== $(date -Is) move to $new_addr via $new_gw"
restart_guests() {
  for ct in "${static_cts[@]}"; do
    net0=$(pct config "$ct" | sed -n 's/^net0: //p')
    new=$(sed -E 's/(^|,)ip=[^,]*/\1ip=dhcp/; s/,gw=[^,]*//' <<<"$net0")
    echo "CT $ct: net0 -> $new"
    pct set "$ct" -net0 "$new"
  done
  for ct in $(pct list | awk 'NR > 1 && $2 == "running" {print $1}'); do echo "CT $ct: restart"; pct reboot "$ct" || true; done
  for vm in $(qm list | awk 'NR > 1 && $3 == "running" {print $1}'); do echo "VM $vm: restart"; qm reboot "$vm" || true; done
}
if (( node_done )); then
  echo "Node already on $new_addr."
  (( ${#static_cts[@]} )) && restart_guests
  echo "=== done"
  exit 0
fi

backup=/root/move-node-network.$(date +%Y%m%d-%H%M%S)
mkdir -p "$backup"
cp -a "$ifaces" /etc/hosts /etc/resolv.conf "$backup/"
echo "Backups in $backup"
cur_ip=${cur_addr%/*} new_ip=${new_addr%/*}
awk -v a="$new_addr" -v g="$new_gw" '
  /^iface vmbr0 /{f=1; print; next}
  /^(iface|auto|source) /{ if (f && !gw) print "\tgateway " g; f=0 }
  f && $1 == "address" {print "\taddress " a; next}
  f && $1 == "gateway" {print "\tgateway " g; gw=1; next}
  {print}
  END { if (f && !gw) print "\tgateway " g }' "$backup/interfaces" >"$ifaces"
sed -i -E "s/^${cur_ip//./\\.}([[:space:]])/${new_ip}\1/" /etc/hosts
[[ -n "$cur_gw" ]] && sed -i -E "s/^nameserver ${cur_gw//./\\.}\$/nameserver ${new_gw}/" /etc/resolv.conf
echo "Reloading the network: $cur_addr -> $new_addr"
ifreload -a

deadline=$(( $(date +%s) + wait_s ))
until ping -c 1 -W 2 "$new_gw" >/dev/null 2>&1; do
  if (( $(date +%s) > deadline )); then
    echo "Can't reach $new_gw after $wait_s s: putting the old network back."
    cp -a "$backup/interfaces" "$ifaces"
    cp -a "$backup/hosts" /etc/hosts
    cp -a "$backup/resolv.conf" /etc/resolv.conf
    ifreload -a
    echo "=== rolled back"
    exit 1
  fi
  sleep 5
done
echo "Reached $new_gw."
restart_guests
echo "=== done"
NODE
)

step "Checking the node ($pve_ssh)"
# shellcheck disable=SC2029  # the arguments are meant for the node
plan=$(ssh "${ssh_opts[@]}" "$pve_ssh" "bash -s -- '$new_addr' '$new_gw' 0 check" <<<"$helper")
echo "$plan"
if (( check )); then exit 0; fi
if grep -q '^Node: already' <<<"$plan" && grep -q 'all on DHCP already' <<<"$plan"; then
  echo "Nothing to do."
  exit 0
fi

cat <<EOF

The node goes offline as soon as this starts, until its switch port is on
the new network. Change the port in UniFi right after. If the node can't
reach $new_gw within $wait_min minutes, it goes back to the old address by
itself and nothing else changes.
EOF
read -r -p "Start the move now? [y/N] " ans </dev/tty
[[ "$ans" =~ ^[Yy] ]] || { echo "Nothing changed."; exit 0; }

step "Starting the move on the node"
ssh "${ssh_opts[@]}" "$pve_ssh" 'cat > /root/move-node-network.sh && chmod 700 /root/move-node-network.sh' <<<"$helper"
# shellcheck disable=SC2029
ssh "${ssh_opts[@]}" "$pve_ssh" \
  "setsid nohup /root/move-node-network.sh '$new_addr' '$new_gw' $((wait_min * 60)) </dev/null >/dev/null 2>&1 &" || true

step "Now change the node's switch port in UniFi"
echo "Waiting up to $((wait_min + 5)) minutes for the node at $new_ip..."
deadline=$(( $(date +%s) + (wait_min + 5) * 60 ))
until ssh "${ssh_opts[@]}" -o ConnectTimeout=5 "root@$new_ip" 'grep -q "^=== done" <(tail -n 20 /root/move-node-network.log)' 2>/dev/null; do
  if (( $(date +%s) > deadline )); then
    echo "No answer from $new_ip. If the node went back to its old address, see /root/move-node-network.log there." >&2
    exit 1
  fi
  sleep 10
done
ssh "${ssh_opts[@]}" "root@$new_ip" 'tail -n 20 /root/move-node-network.log'

step "Saving the new address on this computer"
for key in PROXMOX_VE_ENDPOINT PVE_SSH TF_VAR_proxmox_ssh_address; do
  val=$("$repo/scripts/env-set.sh" "$key" 2>/dev/null || true)
  if [[ "$val" =~ (^|[@/])([0-9]+(\.[0-9]+){3})([:/]|$) && "${BASH_REMATCH[2]}" != "$new_ip" ]]; then
    "$repo/scripts/env-set.sh" "$key" "${val/${BASH_REMATCH[2]}/$new_ip}"
    echo "  $key now uses $new_ip"
  fi
done
inv="$repo/ansible/inventory/hosts.yml"
if [[ -f "$inv" ]] && grep -qE '^    pve_lan: [0-9.]+$' "$inv"; then
  sed -i.bak -E "s/^(    pve_lan: ).*/\1$new_ip/" "$inv" && rm -f "$inv.bak"
  echo "  pve_lan in ansible/inventory/hosts.yml is $new_ip"
fi

cat <<EOF

Done. Left for you in UniFi: point each network's DHCP DNS server at
AdGuard's new address (scripts/hosts.sh lists every guest's address).
EOF
