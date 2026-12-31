output "configured" {
  description = "Whether this apply configured the VM with Ansible (the configure input)."
  value       = module.iap_session.configured
}

output "configured_hosts" {
  description = "Inventory names of the hosts Ansible configured in this apply. Empty when configure is false."
  value       = sort(keys(module.iap_session.ansible_hosts))
}

output "instance_name" {
  description = "Name of the VM."
  value       = module.compute_instance.name
}

output "instance_zone" {
  description = "Zone that holds the VM."
  value       = module.compute_instance.zone
}

output "internal_address" {
  description = "The VM's internal IPv4 address. It has no external one."
  value       = module.compute_instance.internal_address
}

output "network_name" {
  description = "Name of the network the VM sits in."
  value       = module.network.network_name
}

output "outbound_internet" {
  description = "Whether the VM has a way out to the internet through a Cloud NAT gateway."
  value       = var.outbound_internet
}

output "service_account_email" {
  description = "Email address of the service account the VM runs as."
  value       = module.compute_instance.service_account_email
}

output "ssh_command" {
  description = "The gcloud command that opens an SSH session to the VM through Identity-Aware Proxy, for anyone named in os_login_members or os_admin_login_members."
  value       = module.compute_instance.ssh_command
}
