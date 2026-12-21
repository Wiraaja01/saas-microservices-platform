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
  # Kandidat image lokal di dalam pool (base/ dulu supaya image yang sudah
  # dikelola manual tetap terpakai, lalu lokasi datar).
  local_images = [
    "${var.pool_path}/base/noble-server-cloudimg-amd64.img",
    "${var.pool_path}/noble-server-cloudimg-amd64.img",
  ]
  # base_image_url eksplisit menang. Kalau kosong: pakai file lokal yang ada,
  # terakhir baru unduh dari situs resmi Ubuntu.
  base_image_url = (
    var.base_image_url != "" ? var.base_image_url :
    fileexists(local.local_images[0]) ? "file://${local.local_images[0]}" :
    fileexists(local.local_images[1]) ? "file://${local.local_images[1]}" :
    "https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img"
  )
}


# Base image: diunduh/disalin sekali ke pool. Disk VM memakai file ini sebagai
# backing store, jadi base image tetap bersih dan bisa dipakai VM lain.
resource "libvirt_volume" "base" {
  name = "ubuntu-noble-base.qcow2"
  pool = var.pool
  target = {
    format = {
      type = "qcow2"
    }
  }
  create = {
    content = {
      url = local.base_image_url
    }
  }
}

# Disk root VM: copy-on-write dari base image.
resource "libvirt_volume" "root" {
  name     = "${var.vm_name}-root.qcow2"
  pool     = var.vm_pool
  capacity = var.disk_capacity_bytes
  target = {
    format = {
      type = "qcow2"
    }
    # qemu berjalan sebagai libvirt-qemu, bukan root. Tanpa ini file qcow2
    # dibuat root:root 0600 dan VM gagal boot (tidak pernah dapat DHCP lease).
    permissions = {
      owner = var.qemu_uid
      group = var.qemu_gid
      mode  = "0600"
    }
  }
  backing_store = {
    path = libvirt_volume.base.path
    format = {
      type = "qcow2"
    }
  }
}

# Seed cloud-init (NoCloud, label "cidata") berisi user-data + meta-data.
resource "libvirt_cloudinit_disk" "seed" {
  name = "${var.vm_name}-seed"
  user_data = templatefile("${path.module}/templates/user-data.yaml.tftpl", {
    hostname       = var.vm_name
    ssh_user       = var.ssh_user
    ssh_public_key = var.ssh_public_key
    k3s_channel    = var.k3s_channel
  })
  meta_data = yamlencode({
    "instance-id"    = var.vm_name
    "local-hostname" = var.vm_name
  })
  network_config = templatefile("${path.module}/templates/network-config.yaml.tftpl", {
    mac_address = var.vm_mac
  })
}

# Seed harus diunggah sebagai volume supaya bisa dipasang sebagai cdrom.
resource "libvirt_volume" "seed" {
  name = "${var.vm_name}-seed.iso"
  pool = var.vm_pool
  create = {
    content = {
      url = libvirt_cloudinit_disk.seed.path
    }
  }
}

resource "libvirt_domain" "k3s" {
  name   = var.vm_name
  memory = var.memory_kib # default unit KiB
  vcpu   = var.vcpu
  type   = "kvm"

  os = {
    type         = "hvm"
    type_arch    = "x86_64"
    type_machine = "q35"
    boot_devices = [{ dev = "hd" }]
  }

  # Tanpa ACPI, perangkat virtio (disk vda dan NIC) tidak bisa keluar dari
  # state D3cold di mesin q35: kernel tidak melihat rootfs dan DHCP tidak jalan.
  features = {
    acpi = true
    apic = {}
  }

  devices = {
    disks = [
      {
        source = {
          volume = {
            pool   = var.vm_pool
            volume = libvirt_volume.root.name
          }
        }
        target = {
          dev = "vda"
          bus = "virtio"
        }
        driver = {
          type = "qcow2"
        }
      },
      {
        device = "cdrom"
        source = {
          volume = {
            pool   = var.vm_pool
            volume = libvirt_volume.seed.name
          }
        }
        target = {
          dev = "sda"
          bus = "sata"
        }
      },
    ]

    interfaces = [
      {
        type  = "network"
        model = { type = "virtio" }
        mac   = { address = var.vm_mac }
        source = {
          network = {
            network = var.network_name
          }
        }
        # Tunggu DHCP lease supaya IP sudah ada sebelum apply selesai.
        # Kalau memakai bridge, hapus blok ini dan pakai IP statis.
        wait_for_ip = {
          source  = "lease"
          timeout = 300
        }
      },
    ]

    # Channel untuk qemu-guest-agent (dipakai virsh domifaddr --source agent).
    channels = [
      {
        target = {
          virt_io = {
            name = "org.qemu.guest_agent.0"
          }
        }
      },
    ]

    # Serial console supaya bisa debug lewat: virsh console <nama-vm>
    consoles = [
      {
        type = "pty"
        target = {
          type = "serial"
          port = "0"
        }
      },
    ]
  }

  running = true
}

# Ambil IP VM dari lease DHCP libvirt, supaya langsung muncul di output.
data "libvirt_domain_interface_addresses" "k3s" {
  domain = libvirt_domain.k3s.name
  source = "lease"
}

# =============================================================================
# VM_APP_02 sementara di root, sebelum inventory dipindah ke module/for_each.
# =============================================================================

resource "libvirt_volume" "root_vm02" {
  name     = "${var.vm02_name}-root.qcow2"
  pool     = var.vm_pool
  capacity = var.vm02_disk_capacity_bytes

  target = {
    format = {
      type = "qcow2"
    }
    permissions = {
      owner = var.qemu_uid
      group = var.qemu_gid
      mode  = "0600"
    }
  }

  backing_store = {
    path = libvirt_volume.base.path
    format = {
      type = "qcow2"
    }
  }
}

resource "libvirt_cloudinit_disk" "seed_vm02" {
  name = "${var.vm02_name}-seed"

  user_data = templatefile("${path.module}/templates/user-data-agent.yaml.tftpl", {
    hostname       = var.vm02_name
    ssh_user       = var.ssh_user
    ssh_public_key = var.ssh_public_key
    k3s_channel    = var.k3s_channel
    server_url     = var.k3s_server_url
    k3s_token      = var.k3s_token
  })

  meta_data = yamlencode({
    "instance-id"    = var.vm02_name
    "local-hostname" = var.vm02_name
  })

  network_config = templatefile("${path.module}/templates/network-config-agent.yaml.tftpl", {
    mac_address = var.vm02_mac
  })
}

resource "libvirt_volume" "seed_vm02" {
  name = "${var.vm02_name}-seed.iso"
  pool = var.vm_pool

  create = {
    content = {
      url = libvirt_cloudinit_disk.seed_vm02.path
    }
  }
}

resource "libvirt_domain" "worker" {
  name   = var.vm02_name
  memory = var.vm02_memory_kib
  vcpu   = var.vm02_vcpu
  type   = "kvm"

  os = {
    type         = "hvm"
    type_arch    = "x86_64"
    type_machine = "q35"
    boot_devices = [{ dev = "hd" }]
  }

  features = {
    acpi = true
    apic = {}
  }

  devices = {
    disks = [
      {
        source = {
          volume = {
            pool   = var.vm_pool
            volume = libvirt_volume.root_vm02.name
          }
        }
        target = {
          dev = "vda"
          bus = "virtio"
        }
        driver = {
          type = "qcow2"
        }
      },
      {
        device = "cdrom"
        source = {
          volume = {
            pool   = var.vm_pool
            volume = libvirt_volume.seed_vm02.name
          }
        }
        target = {
          dev = "sda"
          bus = "sata"
        }
      },
    ]

    interfaces = [
      {
        type  = "network"
        model = { type = "virtio" }
        mac   = { address = var.vm02_mac }
        source = {
          network = {
            network = var.network_name
          }
        }
        wait_for_ip = {
          source  = "lease"
          timeout = 300
        }
      },
    ]

    channels = [
      {
        target = {
          virt_io = {
            name = "org.qemu.guest_agent.0"
          }
        }
      },
    ]

    consoles = [
      {
        type = "pty"
        target = {
          type = "serial"
          port = "0"
        }
      },
    ]
  }

  running = true
}

data "libvirt_domain_interface_addresses" "worker" {
  domain = libvirt_domain.worker.name
  source = "lease"
}
