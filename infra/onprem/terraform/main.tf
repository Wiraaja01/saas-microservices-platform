terraform {
  required_version = ">= 1.6"
  required_providers {
    libvirt = {
      source  = "dmacvicar/libvirt"
      version = "0.9.9"
    }
  }
}

provider "libvirt" {
  uri = var.libvirt_uri
}

locals {
  # Daftar VM. Mau tambah VM? Tambah satu blok di sini.
  vms = {
    server = {
      name      = var.vm_name
      mac       = var.vm_mac
      memory    = var.memory_kib
      vcpu      = var.vcpu
      disk      = var.disk_capacity_bytes
      user_data = "user-data.yaml.tftpl"
      network   = "network-config.yaml.tftpl"
    }
    worker = {
      name      = var.vm02_name
      mac       = var.vm02_mac
      memory    = var.vm02_memory_kib
      vcpu      = var.vm02_vcpu
      disk      = var.vm02_disk_capacity_bytes
      user_data = "user-data-agent.yaml.tftpl"
      network   = "network-config-agent.yaml.tftpl"
    }
    monitoring = {
      name      = var.vm03_name
      mac       = var.vm03_mac
      memory    = var.vm03_memory_kib
      vcpu      = var.vm03_vcpu
      disk      = var.vm03_disk_capacity_bytes
      user_data = "user-data-monitoring.yaml.tftpl"
      network   = "network-config.yaml.tftpl"
    }
  }

  # Pakai URL dari variabel, lalu file lokal, terakhir unduh.
  local_images = [
    "${var.pool_path}/base/noble-server-cloudimg-amd64.img",
    "${var.pool_path}/noble-server-cloudimg-amd64.img",
  ]
  base_image_url = (
    var.base_image_url != "" ? var.base_image_url :
    fileexists(local.local_images[0]) ? "file://${local.local_images[0]}" :
    fileexists(local.local_images[1]) ? "file://${local.local_images[1]}" :
    "https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img"
  )
}

# 1. Image Ubuntu master, dipakai semua VM
resource "libvirt_volume" "base" {
  name   = "ubuntu-noble-base.qcow2"
  pool   = var.pool
  target = { format = { type = "qcow2" } }
  create = { content = { url = local.base_image_url } }
}

# 2. Harddisk tiap VM
resource "libvirt_volume" "root" {
  for_each = local.vms

  name     = "${each.value.name}-root.qcow2"
  pool     = var.vm_pool
  capacity = each.value.disk
  target = {
    format      = { type = "qcow2" }
    permissions = { owner = var.qemu_uid, group = var.qemu_gid, mode = "0600" }
  }
  backing_store = {
    path   = libvirt_volume.base.path
    format = { type = "qcow2" }
  }
}

# 3. Setup awal (cloud-init)
resource "libvirt_cloudinit_disk" "seed" {
  for_each = local.vms

  name = "${each.value.name}-seed"
  user_data = templatefile("${path.module}/templates/${each.value.user_data}", {
    hostname       = each.value.name
    ssh_user       = var.ssh_user
    ssh_public_key = var.ssh_public_key
    k3s_channel    = var.k3s_channel
    server_url     = var.k3s_server_url
    k3s_token      = var.k3s_token
  })
  meta_data = yamlencode({
    "instance-id"    = each.value.name
    "local-hostname" = each.value.name
  })
  network_config = templatefile("${path.module}/templates/${each.value.network}", {
    mac_address = each.value.mac
  })
}

resource "libvirt_volume" "seed" {
  for_each = local.vms

  name   = "${each.value.name}-seed.iso"
  pool   = var.vm_pool
  create = { content = { url = libvirt_cloudinit_disk.seed[each.key].path } }
}

# 4. VM-nya
resource "libvirt_domain" "vm" {
  for_each = local.vms

  name    = each.value.name
  memory  = each.value.memory # KiB
  vcpu    = each.value.vcpu
  type    = "kvm"
  running = true

  os = {
    type         = "hvm"
    type_arch    = "x86_64"
    type_machine = "q35"
    boot_devices = [{ dev = "hd" }]
  }

  # Wajib: tanpa ACPI, disk dan jaringan tidak terbaca.
  features = { acpi = true, apic = {} }

  devices = {
    disks = [
      {
        source = { volume = { pool = var.vm_pool, volume = libvirt_volume.root[each.key].name } }
        target = { dev = "vda", bus = "virtio" }
        driver = { type = "qcow2" }
      },
      {
        device = "cdrom"
        source = { volume = { pool = var.vm_pool, volume = libvirt_volume.seed[each.key].name } }
        target = { dev = "sda", bus = "sata" }
      },
    ]
    interfaces = [{
      type        = "network"
      model       = { type = "virtio" }
      mac         = { address = each.value.mac }
      source      = { network = { network = var.network_name } }
      wait_for_ip = { source = "lease", timeout = 300 }
    }]
    channels = [{ target = { virt_io = { name = "org.qemu.guest_agent.0" } } }]
    consoles = [{ type = "pty", target = { type = "serial", port = "0" } }]
  }
}

data "libvirt_domain_interface_addresses" "vm" {
  for_each = local.vms
  domain   = libvirt_domain.vm[each.key].name
  source   = "lease"
}

# =============================================================================
# Moved blocks: zero-diff refactor dari flat resources ke for_each map.
# =============================================================================

# VM_APP_01 (server)
moved {
  from = libvirt_volume.root
  to   = libvirt_volume.root["server"]
}

moved {
  from = libvirt_cloudinit_disk.seed
  to   = libvirt_cloudinit_disk.seed["server"]
}

moved {
  from = libvirt_volume.seed
  to   = libvirt_volume.seed["server"]
}

moved {
  from = libvirt_domain.k3s
  to   = libvirt_domain.vm["server"]
}

moved {
  from = data.libvirt_domain_interface_addresses.k3s
  to   = data.libvirt_domain_interface_addresses.vm["server"]
}

# VM_APP_02 (worker)
moved {
  from = libvirt_volume.root_vm02
  to   = libvirt_volume.root["worker"]
}

moved {
  from = libvirt_cloudinit_disk.seed_vm02
  to   = libvirt_cloudinit_disk.seed["worker"]
}

moved {
  from = libvirt_volume.seed_vm02
  to   = libvirt_volume.seed["worker"]
}

moved {
  from = libvirt_domain.worker
  to   = libvirt_domain.vm["worker"]
}

moved {
  from = data.libvirt_domain_interface_addresses.worker
  to   = data.libvirt_domain_interface_addresses.vm["worker"]
}
