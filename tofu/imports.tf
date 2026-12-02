# Adopt the guests that already exist, without recreating them.
#
# Do this with the READ-ONLY token (PVEAuditor, see README). Plan and the
# import apply only read from Proxmox and write local state.
#
# 1. Fix the VMIDs below (Proxmox UI shows them, e.g. "100 (adguard)", or run
#    `pct list` / `qm list` on the node). Comment out any guest you don't
#    want to adopt yet: every block left here must point at a real guest.
# 2. Use proxmox_virtual_environment_container for LXCs and
#    proxmox_virtual_environment_vm for full VMs. Swap the type if needed.
# 3. Run:  tofu plan -generate-config-out=guests.tf
#    OpenTofu writes the matching resource blocks for you. Ignore the rest of
#    this plan (it may also want to create HAOS etc.). Don't apply it.
# 4. Paste the lifecycle guards from guests.tf.example into EVERY resource
#    in guests.tf (prevent_destroy + ignore_changes on disks/mount points).
#    LXCs also need the operating_system placeholder described there, or
#    the plan fails with "template_file_id is required".
# 5. Plan only the imports, targeting the adopted guests, e.g.
#      ../scripts/check-plan.sh \
#        -target=proxmox_virtual_environment_container.adguard \
#        -target=proxmox_virtual_environment_container.fileserver
#    Tidy guests.tf and re-run until it passes and shows only imports
#    ("N to import, 0 to add, 0 to change, 0 to destroy"), then
#    `tofu apply safe.tfplan` (it only records them in state).
# 6. Delete each import block once its guest is in state (all of them: delete
#    this file).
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
