locals {
  server_ipv4  = try(flatten([for iface in data.libvirt_domain_interface_addresses.vm["server"].interfaces : [for addr in iface.addrs : addr.addr if addr.type == "ipv4"]])[0], null)
  worker_ipv4_ = try(flatten([for iface in data.libvirt_domain_interface_addresses.vm["worker"].interfaces : [for addr in iface.addrs : addr.addr if addr.type == "ipv4"]])[0], null)
  server_ssh   = "ssh ${var.ssh_user}@${local.server_ipv4}"
  worker_ssh   = "ssh ${var.ssh_user}@${local.worker_ipv4_}"
  vms_map = {
    for k, d in libvirt_domain.vm : k => {
      name = d.name
      uuid = d.uuid
      ipv4 = k == "server" ? local.server_ipv4 : local.worker_ipv4_
      ssh  = k == "server" ? local.server_ssh : local.worker_ssh
    }
  }
}

output "domain_id" {
  description = "ID runtime domain libvirt (0 kalau VM mati)."
  value       = libvirt_domain.vm["server"].id
}

output "domain_uuid" {
  description = "UUID domain, dipakai untuk perintah virsh."
  value       = libvirt_domain.vm["server"].uuid
}

output "domain_name" {
  description = "Nama domain, juga hostname VM."
  value       = libvirt_domain.vm["server"].name
}

output "vm_ipv4" {
  description = "IPv4 VM server dari lease DHCP (null kalau belum ada lease)."
  value       = local.server_ipv4
}

output "ssh_command" {
  description = "Perintah SSH ke server setelah VM dapat IP."
  value       = local.server_ssh
}

output "next_step" {
  description = "Cara mengambil kubeconfig dari server (VM_APP_01) setelah VM hidup."
  value       = "kubeconfig: ${local.server_ssh} 'sudo cat /etc/rancher/k3s/k3s.yaml' > ~/.kube/onprem.yaml"
}

output "worker_ipv4" {
  description = "IPv4 VM_APP_02 dari lease DHCP."
  value       = local.worker_ipv4_
}

output "worker_ssh_command" {
  description = "Perintah SSH ke VM_APP_02."
  value       = local.worker_ssh
}

output "vms" {
  description = "Semua VM dalam map."
  value       = local.vms_map
}