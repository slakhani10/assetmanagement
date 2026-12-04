resource "azurerm_key_vault" "main" {
  name                          = "kv${local.compact}"
  location                      = data.azurerm_resource_group.main.location
  resource_group_name           = data.azurerm_resource_group.main.name
  tenant_id                     = data.azurerm_client_config.current.tenant_id
  sku_name                      = "standard"
  rbac_authorization_enabled    = true
  purge_protection_enabled      = true
  soft_delete_retention_days    = 30
  public_network_access_enabled = local.has_deployer_ips
  tags                          = local.tags

  network_acls {
    default_action = "Deny"
    bypass         = "AzureServices"
    ip_rules       = [for ip in var.deployer_ip_addresses : "${ip}/32"]
  }
}

resource "azurerm_private_endpoint" "vault" {
  name                          = "pe-${local.name}-vault"
  location                      = data.azurerm_resource_group.main.location
  resource_group_name           = data.azurerm_resource_group.main.name
  subnet_id                     = azurerm_subnet.private_endpoints.id
  custom_network_interface_name = "nic-pe-${local.name}-vault"
  tags                          = local.tags

  private_service_connection {
    name                           = "vault"
    private_connection_resource_id = azurerm_key_vault.main.id
    subresource_names              = ["vault"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "vault"
    private_dns_zone_ids = [azurerm_private_dns_zone.zones["vault"].id]
  }
}

resource "azurerm_role_assignment" "deployer_kv" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_role_assignment" "app_kv" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.app.principal_id
  principal_type       = "ServicePrincipal"
}

resource "random_password" "flask_secret" {
  length  = 64
  special = false
}

resource "azurerm_key_vault_secret" "database_url" {
  name         = "database-url"
  value        = local.database_url
  key_vault_id = azurerm_key_vault.main.id
  content_type = "PostgreSQL connection URL"
  depends_on   = [time_sleep.rbac_propagation]
}

resource "azurerm_key_vault_secret" "flask_secret" {
  name         = "flask-secret-key"
  value        = random_password.flask_secret.result
  key_vault_id = azurerm_key_vault.main.id
  content_type = "Flask session signing key"
  depends_on   = [time_sleep.rbac_propagation]
}

resource "azurerm_key_vault_secret" "jumpbox_password" {
  count        = var.enable_jumpbox ? 1 : 0
  name         = "jumpbox-admin-password"
  value        = random_password.jumpbox[0].result
  key_vault_id = azurerm_key_vault.main.id
  content_type = "Jumpbox local admin (${var.jumpbox_admin_username})"
  depends_on   = [time_sleep.rbac_propagation]
}
