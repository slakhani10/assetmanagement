output "resource_group_name" {
  value = data.azurerm_resource_group.main.name
}

output "web_app_name" {
  value = azurerm_linux_web_app.main.name
}

output "web_app_url" {
  description = "Private URL. Resolves to the private endpoint only from inside the VNet (or a peered/VPN-connected network)."
  value       = "https://${azurerm_linux_web_app.main.default_hostname}"
}

output "web_app_private_ip" {
  value = azurerm_private_endpoint.webapp.private_service_connection[0].private_ip_address
}

output "storage_account_name" {
  value = azurerm_storage_account.main.name
}

output "key_vault_name" {
  value = azurerm_key_vault.main.name
}

output "postgres_fqdn" {
  value = azurerm_postgresql_flexible_server.main.fqdn
}

output "nat_egress_ip" {
  description = "The only public IP used for outbound traffic from the VNet."
  value       = azurerm_public_ip.nat.ip_address
}

output "jumpbox_name" {
  value = var.enable_jumpbox ? azurerm_windows_virtual_machine.jumpbox[0].name : null
}

output "jumpbox_admin_username" {
  value = var.enable_jumpbox ? var.jumpbox_admin_username : null
}

output "jumpbox_password_secret" {
  description = "Key Vault secret holding the jumpbox password (also: terraform output -raw jumpbox_admin_password)."
  value       = var.enable_jumpbox ? azurerm_key_vault_secret.jumpbox_password[0].name : null
}

output "jumpbox_admin_password" {
  value     = var.enable_jumpbox ? random_password.jumpbox[0].result : null
  sensitive = true
}

output "entra_app_client_id" {
  value = local.entra_enabled ? var.entra_app_client_id : null
}
