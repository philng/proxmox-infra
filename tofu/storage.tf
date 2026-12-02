# Intentionally empty. Storage is NOT managed by this repo.
#
# - ZFS pools and datasets are created and changed by hand on the node.
# - Proxmox storage entries (Datacenter -> Storage, e.g. local-zfs) are not
#   defined here either. Guests refer to them only by name (datastore_id).
# - Do not add proxmox_virtual_environment_storage_* or other storage
#   resources. scripts/check-guards.sh and scripts/check-plan.sh both fail if
#   any appear.
