# adguard (CT 101) and fileserver (CT 100). Imported from the live guests,
# then made buildable: on a fresh node `scripts/apply.sh` creates both from
# the Debian template that ansible/playbooks/lxc-template.yml downloads, and
# ansible/playbooks/lxc-guests.yml adds what only root can set (bind mounts)
# and installs Samba and AdGuard Home. See README "Rebuilding from scratch".
#
# The existing containers must keep planning as no change: everything that
# differs between "how it was built" and "how it is now" sits in
# ignore_changes, and prevent_destroy refuses any replace.

locals {
  lxc = yamldecode(file("${path.module}/../ansible/inventory/group_vars/proxmox/lxc.yml"))
  # Only used when a container is created (operating_system is ignored after).
  lxc_template_file_id = "${local.lxc.lxc_template_storage}:vztmpl/${local.lxc.lxc_template_name}"
}

resource "proxmox_virtual_environment_container" "adguard" {
  description           = "<div align='center'>\n  <a href='https://community-scripts.org' target='_blank' rel='noopener noreferrer'>\n    <img src='https://raw.githubusercontent.com/community-scripts/ProxmoxVE/main/misc/images/logo-81x112.png' alt='Logo' style='width:81px;height:112px;'/>\n  </a>\n\n  <h2 style='font-size: 24px; margin: 20px 0;'>Adguard LXC</h2>\n\n  <p style='margin: 16px 0;'>\n    <a href='https://community-scripts.org/donate' target='_blank' rel='noopener noreferrer'>\n      <img src='https://img.shields.io/badge/❤️-Sponsoring%20%26%20Donations-FF5E5B' alt='Sponsoring and donations' />\n    </a>\n  </p>\n\n  <p style='margin: 12px 0;'>\n    <a href='https://community-scripts.org/scripts/adguard' target='_blank' rel='noopener noreferrer'>\n      <img src='https://img.shields.io/badge/📦-Open%20Script%20Page-00617f' alt='Open script page' />\n    </a>\n  </p>\n\n  <span style='margin: 0 10px;'>\n    <i class=\"fa fa-github fa-fw\" style=\"color: #f5f5f5;\"></i>\n    <a href='https://github.com/community-scripts/ProxmoxVE' target='_blank' rel='noopener noreferrer' style='text-decoration: none; color: #00617f;'>GitHub</a>\n  </span>\n  <span style='margin: 0 10px;'>\n    <i class=\"fa fa-comments fa-fw\" style=\"color: #f5f5f5;\"></i>\n    <a href='https://github.com/community-scripts/ProxmoxVE/discussions' target='_blank' rel='noopener noreferrer' style='text-decoration: none; color: #00617f;'>Discussions</a>\n  </span>\n  <span style='margin: 0 10px;'>\n    <i class=\"fa fa-exclamation-circle fa-fw\" style=\"color: #f5f5f5;\"></i>\n    <a href='https://github.com/community-scripts/ProxmoxVE/issues' target='_blank' rel='noopener noreferrer' style='text-decoration: none; color: #00617f;'>Issues</a>\n  </span>\n</div>\n"
  environment_variables = {}
  hook_script_file_id   = ""
  node_name             = var.node_name
  pool_id               = null
  protection            = false
  start_on_boot         = true
  started               = true
  tags                  = ["adblock", "community-script"]
  template              = false
  timeout_clone         = null
  timeout_create        = null
  timeout_delete        = null
  timeout_update        = null
  unprivileged          = true
  vm_id                 = 101
  console {
    enabled   = true
    tty_count = 2
    type      = "tty"
  }
  disk {
    acl           = false
    datastore_id  = local.lxc.lxc_rootfs_storage
    mount_options = []
    quota         = false
    replicate     = false
    size          = 2
  }
  features {
    fuse = false
    # The live adguard has keyctl on (a community-scripts default), but only
    # root@pam may set it, so a container built by the API token can't have
    # it. AdGuard Home doesn't need it. ignore_changes keeps the live value.
    keyctl  = false
    mknod   = false
    mount   = []
    nesting = true
  }
  initialization {
    hostname = "adguard"
    ip_config {
      # UniFi hands out the address (reserve this MAC there).
      ipv4 {
        address = "dhcp"
      }
    }
  }
  memory {
    dedicated = 512
    swap      = 512
  }
  network_interface {
    bridge       = "vmbr0"
    enabled      = true
    firewall     = false
    host_managed = false
    mac_address  = "BC:24:11:CE:71:5E"
    mtu          = 0
    name         = "eth0"
    rate_limit   = 0
    vlan_id      = lookup(local.guest_vlans, "adguard", 0)
  }
  operating_system {
    template_file_id = local.lxc_template_file_id
    type             = "debian"
  }

  lifecycle {
    prevent_destroy = true
    ignore_changes = [
      disk,               # root filesystem volume
      mount_point,        # extra volumes and bind mounts of ZFS datasets
      device_passthrough, # /dev/net/tun for Tailscale, added by Ansible
      features,           # live keyctl = true, see features above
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

# __generated__ by OpenTofu
resource "proxmox_virtual_environment_container" "fileserver" {
  description           = ""
  environment_variables = {}
  hook_script_file_id   = ""
  node_name             = var.node_name
  pool_id               = null
  protection            = false
  start_on_boot         = true
  started               = true
  tags                  = []
  template              = false
  timeout_clone         = null
  timeout_create        = null
  timeout_delete        = null
  timeout_update        = null
  unprivileged          = true
  vm_id                 = 100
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
    size          = 8
  }
  features {
    fuse    = false
    keyctl  = false
    mknod   = false
    mount   = []
    nesting = true
  }
  initialization {
    hostname = "fileserver"
    ip_config {
      # UniFi hands out the address (reserve this MAC there).
      ipv4 {
        address = "dhcp"
      }
    }
  }
  memory {
    dedicated = 512
    swap      = 512
  }
  # Bind mounts of the data folders (/mnt/other, /mnt/media, /mnt/unsorted)
  # are not set here: only root@pam may set bind mounts, so the API token
  # can't. ansible/inventory/host_vars/fileserver/lxc.yml lists them and
  # playbooks/lxc-guests.yml adds them on the node. mount_point is in
  # ignore_changes, so the live mounts are never compared or touched.
  network_interface {
    bridge       = "vmbr0"
    enabled      = true
    firewall     = true
    host_managed = false
    mac_address  = "BC:24:11:72:85:F0"
    mtu          = 0
    name         = "eth0"
    rate_limit   = 0
    vlan_id      = lookup(local.guest_vlans, "fileserver", 0)
  }
  operating_system {
    template_file_id = local.lxc_template_file_id
    type             = "debian"
  }

  lifecycle {
    prevent_destroy = true
    ignore_changes = [
      disk,               # root filesystem volume
      mount_point,        # extra volumes and bind mounts of ZFS datasets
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
