locals {
  ipv4_by_key = {
    for k, d in data.libvirt_domain_interface_addresses.vm : k => try(
      flatten([for iface in d.interfaces : [for addr in iface.addrs : addr.addr if addr.type == "ipv4"]])[0],
      null
    )
  }
  ssh_by_key = {
    for k, ip in local.ipv4_by_key : k => "ssh ${var.ssh_user}@${ip}"
  }
  server_ipv4     = local.ipv4_by_key["server"]
  worker_ipv4_    = local.ipv4_by_key["worker"]
  monitoring_ipv4 = local.ipv4_by_key["monitoring"]
  server_ssh      = local.ssh_by_key["server"]
  worker_ssh      = local.ssh_by_key["worker"]
  monitoring_ssh  = local.ssh_by_key["monitoring"]
  vms_map = {
    for k, d in libvirt_domain.vm : k => {
      name = d.name
      uuid = d.uuid
      ipv4 = local.ipv4_by_key[k]
      ssh  = local.ssh_by_key[k]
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
output "monitoring_ipv4" {
  description = "IPv4 VM_MON_01 dari lease DHCP."
  value       = local.monitoring_ipv4
}

output "monitoring_ssh_command" {
  description = "Perintah SSH ke VM_MON_01."
  value       = local.monitoring_ssh
}

output "monitoring_next_step" {
  description = "Langkah awal monitoring di VM_MON_01 (Docker Compose dulu; Helm dipakai dari WSL nanti saat pindah ke k3s)."
  value       = "Docker Compose: ${local.monitoring_ssh} ; nanti k3s standalone: k3s.yaml -> ~/.kube/config.monitoring lalu helm dari WSL"
}
