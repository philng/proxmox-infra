# tandoor (CT 102): Tandoor Recipes, a recipe manager with per-ingredient
# nutrition from USDA FoodData Central. Built from the same Debian template as
# the other containers; ansible/playbooks/tandoor.yml installs PostgreSQL,
# Podman and Tandoor's official image inside it (docs/TANDOOR.md).
#
# Everything lives on the container's own root disk on local-lvm: the
# database, the recipe photos and the nightly backups. No bind mounts, nothing
# on ZFS.

resource "proxmox_virtual_environment_container" "tandoor" {
  description           = "Tandoor Recipes. Managed by OpenTofu (proxmox-infra)."
  environment_variables = {}
  hook_script_file_id   = ""
  node_name             = var.node_name
  pool_id               = null
  protection            = false
  start_on_boot         = true
  started               = true
  tags                  = ["tofu"]
  template              = false
  timeout_clone         = null
  timeout_create        = null
  timeout_delete        = null
  timeout_update        = null
  unprivileged          = true
  vm_id                 = 102
  console {
    enabled   = true
    tty_count = 2
    type      = "tty"
  }
  cpu {
    architecture = "amd64"
    cores        = 2
    limit        = 0
  }
  disk {
    acl           = false
    datastore_id  = local.lxc.lxc_rootfs_storage
    mount_options = []
    quota         = false
    replicate     = false
    size          = 16
  }
  features {
    fuse    = false
    keyctl  = false
    mknod   = false
    mount   = []
    nesting = true # Podman runs containers inside it
  }
  initialization {
    hostname = "tandoor"
    ip_config {
      # UniFi hands out the address (reserve this MAC there).
      ipv4 {
        address = "dhcp"
      }
    }
  }
  memory {
    dedicated = 2048
    swap      = 512
  }
  network_interface {
    bridge       = "vmbr0"
    enabled      = true
    firewall     = true
    host_managed = false
    mac_address  = local.guest_macs["tandoor"]
    mtu          = 0
    name         = "eth0"
    rate_limit   = 0
    vlan_id      = lookup(local.guest_vlans, "tandoor", 0)
  }
  operating_system {
    template_file_id = local.lxc_template_file_id
    type             = "debian"
  }

  lifecycle {
    prevent_destroy = true
    ignore_changes = [
      disk,               # root filesystem volume
      mount_point,        # extra volumes (none here)
      device_passthrough, # /dev/net/tun for Tailscale, added by Ansible
      operating_system,   # only used at creation; Proxmox doesn't record the template
      cpu[0].units,
      initialization[0].entrypoint,
      timeout_clone,
      timeout_create,
      timeout_delete,
      timeout_start,
      timeout_update,
    ]
  }
}
