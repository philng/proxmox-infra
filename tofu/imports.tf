# Adopt the guests that already exist, without recreating them.
#
# 1. Fix the VMIDs below (Proxmox UI shows them, e.g. "100 (adguard)").
# 2. Use proxmox_virtual_environment_container for LXCs and
#    proxmox_virtual_environment_vm for full VMs. Swap the type if needed.
# 3. Run:  tofu plan -generate-config-out=guests.tf
#    OpenTofu writes the matching resource blocks for you.
# 4. Tidy guests.tf, re-run `tofu plan` until it says "No changes",
#    then `tofu apply` (it only records them in state).
# 5. Delete this file once the import is applied.
#
# Import ID format: "<node>/<vmid>"

import {
  to = proxmox_virtual_environment_container.fileserver
  id = "pve/100" # TODO: real node/VMID
}

import {
  to = proxmox_virtual_environment_container.adguard
  id = "pve/101" # TODO: real node/VMID
}

import {
  to = proxmox_virtual_environment_vm.fedora
  id = "pve/102" # TODO: real node/VMID
}
