# workout (CT 103): the Speediance MCP server (labatt/speediance-mcp) and
# Claude Code, side by side. Claude Code starts the MCP server itself over
# stdio, so it never listens on any port; you reach Claude Code from your
# phone or claude.ai through Remote Control, an outbound connection.
# ansible/playbooks/workout.yml installs both (docs/WORKOUT.md).
#
# Everything lives on the container's own root disk on local-lvm: the
# Speediance login, the coaching memory and its nightly backups. No bind
# mounts, nothing on ZFS.

resource "proxmox_virtual_environment_container" "workout" {
  description           = "Speediance MCP and Claude Code (workout coach). Managed by OpenTofu (proxmox-infra)."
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
  vm_id                 = 103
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
    nesting = true # systemd in Debian 13 and Claude Code's sandbox need it
  }
  initialization {
    hostname = "workout"
    ip_config {
      # UniFi hands out the address (reserve this MAC there).
      ipv4 {
        address = "dhcp"
      }
    }
  }
  memory {
    dedicated = 4096 # Claude Code asks for 4 GB
    swap      = 1024
  }
  network_interface {
    bridge       = "vmbr0"
    enabled      = true
    firewall     = true
    host_managed = false
    mac_address  = local.guest_macs["workout"]
    mtu          = 0
    name         = "eth0"
    rate_limit   = 0
    vlan_id      = lookup(local.guest_vlans, "workout", 0)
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
