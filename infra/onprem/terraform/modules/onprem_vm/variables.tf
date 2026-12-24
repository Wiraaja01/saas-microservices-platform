variable "vm_pool" {
  description = "Nama storage pool libvirt untuk disk VM (root + seed), mis. kvm-vms yang menunjuk ke VHDX ext4 di D:\\kvm-vms."
  type        = string
  default     = "default"
}

variable "network_name" {
    type = string
    default = "default"
}

variable "pool_path" {
    description = "Direktori host untuk pool storage image"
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
}

variable "memory_kib" {
    type        = number
    default     = 4194304
}

variable "vcpu" {
    type        = number
    default     = 2
}

variable "disk_capacity_bytes" {
    type        = number
    default     = 34359738368
}

variable "qemu_uid" {
    type        = string
    default     = "64055"
}

variable "qemu_gid" {
    type        = string
    default     = "991"
}

variable "ssh_pub_key" {
    description = "Public key SSH untuk akses ke VM."
    type        = string
}

variable "ssh_user" {
    description = "Username untuk akses SSH ke VM."
    type        = string
    default     = "ubuntu"
}

variable "ssh_port" {
    description = "Port SSH untuk akses ke VM."
    type        = number
    default     = 22
}






