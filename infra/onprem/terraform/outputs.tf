output "domain_id" {
  description = "ID runtime domain libvirt (0 kalau VM mati)."
  value       = libvirt_domain.k3s.id
}

output "domain_uuid" {
  description = "UUID domain, dipakai untuk perintah virsh."
  value       = libvirt_domain.k3s.uuid
}

output "domain_name" {
  description = "Nama domain, juga hostname VM."
  value       = libvirt_domain.k3s.name
}

output "vm_ipv4" {
  description = "IPv4 VM dari lease DHCP (null kalau belum ada lease)."
  value = try(
    flatten([
      for iface in data.libvirt_domain_interface_addresses.k3s.interfaces : [
        for addr in iface.addrs : addr.addr if addr.type == "ipv4"
      ]
    ])[0],
    null
  )
}

output "ssh_command" {
  description = "Perintah SSH siap pakai setelah VM dapat IP."
  value       = "ssh ${var.ssh_user}@${try(flatten([for iface in data.libvirt_domain_interface_addresses.k3s.interfaces : [for addr in iface.addrs : addr.addr if addr.type == "ipv4"]])[0], "<ip-vm>")}"
}

output "next_step" {
  description = "Cara mengambil IP dan kubeconfig setelah VM hidup."
  value       = "kubeconfig: ssh ${var.ssh_user}@<IP> 'sudo cat /etc/rancher/k3s/k3s.yaml' > ~/.kube/onprem.yaml"
}

output "worker_ipv4" {
  description = "IPv4 VM_APP_02 dari lease DHCP."
  value = try(
    flatten([
      for iface in data.libvirt_domain_interface_addresses.worker.interfaces : [
        for addr in iface.addrs : addr.addr if addr.type == "ipv4"
      ]
    ])[0],
    null
  )
}

output "worker_ssh_command" {
  description = "Perintah SSH ke VM_APP_02."
  value       = "ssh ${var.ssh_user}@${try(flatten([for iface in data.libvirt_domain_interface_addresses.worker.interfaces : [for addr in iface.addrs : addr.addr if addr.type == "ipv4"]])[0], "<ip-vm>")}"
}
