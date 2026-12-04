output "resource_group_name" {
  value = azurerm_resource_group.main.name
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

output "app_package_blob" {
  value = azurerm_storage_blob.app_package.name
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
  description = "Client ID of the Entra ID app registration used for sign-in (Entra admin center → App registrations)."
  value       = var.enable_entra_auth ? azuread_application.web[0].client_id : null
}

output "entra_enterprise_app_object_id" {
  description = "Enterprise application (service principal) to which users/groups are assigned."
  value       = var.enable_entra_auth ? azuread_service_principal.web[0].object_id : null
}
