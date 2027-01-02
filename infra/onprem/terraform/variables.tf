variable "libvirt_uri" {
  description = "Koneksi libvirt. qemu:///system untuk host lokal, qemu+ssh://user@host/system untuk remote."
  type        = string
  default     = "qemu:///system"
}

variable "pool" {
  description = "Nama storage pool libvirt untuk base image (di C, pool default)."
  type        = string
  default     = "default"
}

variable "vm_pool" {
  description = "Nama storage pool libvirt untuk disk VM (root + seed), mis. kvm-vms yang menunjuk ke VHDX ext4 di D:\\kvm-vms."
  type        = string
  default     = "kvm-vms"
}

variable "pool_path" {
  description = "Direktori host untuk storage pool. Harus bisa ditulis libvirtd (root)."
  type        = string
  default     = "/var/lib/libvirt/images"
}

variable "vm_name" {
  description = "Nama domain sekaligus hostname VM."
  type        = string
  default     = "vm-app"
}

variable "vm_mac" {
  description = "MAC address tetap, dipakai untuk match di network-config cloud-init. Harus huruf kecil."
  type        = string
  default     = "52:54:00:aa:bb:01"
}

variable "memory_kib" {
  description = "RAM VM dalam KiB (default libvirt). 4194304 = 4 GiB."
  type        = number
  default     = 4194304
}

variable "vcpu" {
  description = "Jumlah vCPU."
  type        = number
  default     = 2
}

variable "disk_capacity_bytes" {
  description = "Kapasitas disk root dalam byte. 34359738368 = 32 GiB."
  type        = number
  default     = 34359738368
}

variable "base_image_url" {
  description = "Sumber base image. Kosongkan untuk auto: file lokal di pool_path kalau ada, kalau tidak unduh dari Ubuntu. Bisa http(s)://, file://, atau path lokal."
  type        = string
  default     = ""
}

variable "qemu_uid" {
  description = "UID user qemu/libvirt (libvirt-qemu di Ubuntu/Debian; cek: id libvirt-qemu). Dipakai agar disk root bisa dibaca proses qemu."
  type        = string
  default     = "64055"
}

variable "qemu_gid" {
  description = "GID grup disk qemu. Di Ubuntu/Debian libvirt memakai grup kvm (cek: getent group kvm); 991 di host ini."
  type        = string
  default     = "991"
}

variable "network_name" {
  description = "Nama network libvirt, mis. default (NAT). Ganti sesuai network Anda."
  type        = string
  default     = "default"
}

variable "ssh_user" {
  description = "User cloud-init yang dibuat untuk login SSH."
  type        = string
  default     = "ubuntu"
}

variable "ssh_public_key" {
  description = "Public key SSH (isi file ~/.ssh/id_rsa.pub atau id_ed25519.pub). Jangan taruh private key di sini."
  type        = string
  sensitive   = false
}

variable "k3s_channel" {
  description = "Channel instalasi k3s: stable, latest, atau testing. Atur di template kalau perlu pin versi."
  type        = string
  default     = "stable"
}

# --- VM_APP_02 (worker) -----------------------------------------------------
variable "vm02_name" {
  description = "Nama domain sekaligus hostname worker."
  type        = string
  default     = "VM_APP_02"
}

variable "vm02_mac" {
  description = "MAC address worker, harus unik dan huruf kecil."
  type        = string
  default     = "52:54:00:aa:bb:02"
}

variable "vm02_memory_kib" {
  description = "RAM worker dalam KiB. 2097152 = 2 GiB."
  type        = number
  default     = 2097152
}

variable "vm02_vcpu" {
  description = "Jumlah vCPU worker."
  type        = number
  default     = 2
}

variable "vm02_disk_capacity_bytes" {
  description = "Kapasitas disk root worker. 34359738368 = 32 GiB."
  type        = number
  default     = 34359738368
}

variable "k3s_server_url" {
  description = "URL API server k3s yang di-join worker."
  type        = string
  default     = "https://192.168.122.55:6443"
}

variable "k3s_token" {
  description = "Token join k3s agent dari /var/lib/rancher/k3s/server/node-token."
  type        = string
  default     = ""
  sensitive   = true
}

# --- VM_MON_01 (monitoring) -------------------------------------------------
variable "vm03_name" {
  description = "Nama domain sekaligus hostname VM monitoring."
  type        = string
  default     = "VM_MON"
}

variable "vm03_mac" {
  description = "MAC address VM monitoring, harus unik dan huruf kecil."
  type        = string
  default     = "52:54:00:aa:bb:03"
}

variable "vm03_memory_kib" {
  description = "RAM VM monitoring dalam KiB. 3145728 = 3 GiB (cukup untuk Docker Compose atau k3s + Helm LGTM skala lab)."
  type        = number
  default     = 3145728
}

variable "vm03_vcpu" {
  description = "Jumlah vCPU VM monitoring."
  type        = number
  default     = 2
}

variable "vm03_disk_capacity_bytes" {
  description = "Kapasitas disk root VM monitoring. 51539607552 = 48 GiB (ruang untuk image + log/metrics)."
  type        = number
  default     = 51539607552
}

variable "monitoring_install_k3s" {
  description = "true = install k3s server standalone di VM monitoring saat cloud-init (tanpa Argo CD). false = hanya Docker Compose + Helm CLI."
  type        = bool
  default     = false
}
