# __generated__ by OpenTofu

# __generated__ by OpenTofu
resource "proxmox_virtual_environment_container" "adguard" {
  description           = "<div align='center'>\n  <a href='https://community-scripts.org' target='_blank' rel='noopener noreferrer'>\n    <img src='https://raw.githubusercontent.com/community-scripts/ProxmoxVE/main/misc/images/logo-81x112.png' alt='Logo' style='width:81px;height:112px;'/>\n  </a>\n\n  <h2 style='font-size: 24px; margin: 20px 0;'>Adguard LXC</h2>\n\n  <p style='margin: 16px 0;'>\n    <a href='https://community-scripts.org/donate' target='_blank' rel='noopener noreferrer'>\n      <img src='https://img.shields.io/badge/❤️-Sponsoring%20%26%20Donations-FF5E5B' alt='Sponsoring and donations' />\n    </a>\n  </p>\n\n  <p style='margin: 12px 0;'>\n    <a href='https://community-scripts.org/scripts/adguard' target='_blank' rel='noopener noreferrer'>\n      <img src='https://img.shields.io/badge/📦-Open%20Script%20Page-00617f' alt='Open script page' />\n    </a>\n  </p>\n\n  <span style='margin: 0 10px;'>\n    <i class=\"fa fa-github fa-fw\" style=\"color: #f5f5f5;\"></i>\n    <a href='https://github.com/community-scripts/ProxmoxVE' target='_blank' rel='noopener noreferrer' style='text-decoration: none; color: #00617f;'>GitHub</a>\n  </span>\n  <span style='margin: 0 10px;'>\n    <i class=\"fa fa-comments fa-fw\" style=\"color: #f5f5f5;\"></i>\n    <a href='https://github.com/community-scripts/ProxmoxVE/discussions' target='_blank' rel='noopener noreferrer' style='text-decoration: none; color: #00617f;'>Discussions</a>\n  </span>\n  <span style='margin: 0 10px;'>\n    <i class=\"fa fa-exclamation-circle fa-fw\" style=\"color: #f5f5f5;\"></i>\n    <a href='https://github.com/community-scripts/ProxmoxVE/issues' target='_blank' rel='noopener noreferrer' style='text-decoration: none; color: #00617f;'>Issues</a>\n  </span>\n</div>\n"
  environment_variables = {}
  hook_script_file_id   = ""
  node_name             = "dangerface"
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
  vm_id                 = null
  console {
    enabled   = true
    tty_count = 2
    type      = "tty"
  }
  disk {
    acl           = false
    datastore_id  = "local-lvm"
    mount_options = []
    quota         = false
    replicate     = false
    size          = 2
  }
  features {
    fuse    = false
    keyctl  = true
    mknod   = false
    mount   = []
    nesting = true
  }
  initialization {
    hostname = "adguard"
    ip_config {
      ipv4 {
        address = "192.168.1.211/24"
        gateway = "192.168.1.1"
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
    vlan_id      = 0
  }
  operating_system {
    template_file_id = "local:vztmpl/imported-placeholder.tar.zst" # placeholder, see guests.tf.example
    type             = "debian"
  }

  lifecycle {
    prevent_destroy = true
    ignore_changes = [
      disk,               # root filesystem volume
      mount_point,        # extra volumes and bind mounts of ZFS datasets
      device_passthrough, # /dev/net/tun for Tailscale, added by Ansible
      operating_system,   # template_file_id is a placeholder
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
  node_name             = "dangerface"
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
  vm_id                 = null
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
    datastore_id  = "local-lvm"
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
      ipv4 {
        address = "192.168.1.100/24"
        gateway = "192.168.1.1"
      }
    }
  }
  memory {
    dedicated = 512
    swap      = 512
  }
  mount_point {
    acl           = false
    backup        = false
    mount_options = []
    path          = "/mnt/other"
    quota         = false
    read_only     = false
    replicate     = true
    shared        = false
    size          = ""
    volume        = "/ironmountain/other"
  }
  mount_point {
    acl           = false
    backup        = false
    mount_options = []
    path          = "/mnt/media"
    quota         = false
    read_only     = false
    replicate     = true
    shared        = false
    size          = ""
    volume        = "/disastersurvival/media"
  }
  mount_point {
    acl           = false
    backup        = false
    mount_options = []
    path          = "/mnt/unsorted"
    quota         = false
    read_only     = false
    replicate     = true
    shared        = false
    size          = ""
    volume        = "/disastersurvival/unsorted"
  }
  network_interface {
    bridge       = "vmbr0"
    enabled      = true
    firewall     = true
    host_managed = false
    mac_address  = "BC:24:11:72:85:F0"
    mtu          = 0
    name         = "eth0"
    rate_limit   = 0
    vlan_id      = 0
  }
  operating_system {
    template_file_id = "local:vztmpl/imported-placeholder.tar.zst" # placeholder, see guests.tf.example
    type             = "debian"
  }

  lifecycle {
    prevent_destroy = true
    ignore_changes = [
      disk,               # root filesystem volume
      mount_point,        # extra volumes and bind mounts of ZFS datasets
      device_passthrough, # /dev/net/tun for Tailscale, added by Ansible
      operating_system,   # template_file_id is a placeholder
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
