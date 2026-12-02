# Adopt the guests that already exist, without recreating them.
#
# Do this with the READ-ONLY token (PVEAuditor, see README). Plan and the
# import apply only read from Proxmox and write local state.
#
# 1. Fix the VMIDs below (Proxmox UI shows them, e.g. "100 (adguard)").
# 2. Use proxmox_virtual_environment_container for LXCs and
#    proxmox_virtual_environment_vm for full VMs. Swap the type if needed.
# 3. Run:  tofu plan -generate-config-out=guests.tf
#    OpenTofu writes the matching resource blocks for you.
# 4. Paste the lifecycle guards from guests.tf.example into EVERY resource
#    in guests.tf (prevent_destroy + ignore_changes on disks/mount points).
# 5. Tidy guests.tf and re-run until ../scripts/check-plan.sh passes and the
#    plan shows only imports ("0 to add, 0 to change, 0 to destroy"), then
#    `tofu apply safe.tfplan` (it only records them in state).
# 6. Delete this file once the import is applied.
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
