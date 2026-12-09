output "vnet_id" {
  description = "Pass to the platform configuration as hub_vnet_id."
  value       = azurerm_virtual_network.runners.id
}

output "nat_egress_ip" {
  description = "Public IP the runners' outbound traffic comes from."
  value       = azurerm_public_ip.nat.ip_address
}

output "runner_vm_names" {
  description = "Runner VMs; the workflow registers each one with GitHub under this name."
  value       = azurerm_linux_virtual_machine.runner[*].name
}

output "runner_labels" {
  description = "Comma-separated labels the runners register with."
  value       = "self-hosted,${local.runner_label}"
}
