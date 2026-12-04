output "vnet_id" {
  description = "Pass to the platform configuration as hub_vnet_id."
  value       = azurerm_virtual_network.runners.id
}

output "nat_egress_ip" {
  description = "Public IP the runners' outbound traffic comes from."
  value       = azurerm_public_ip.nat.ip_address
}

output "runner_names" {
  value = azurerm_linux_virtual_machine.runner[*].name
}

output "runner_label" {
  value = var.runner_label
}
