data "azurerm_client_config" "current" {}

resource "random_string" "suffix" {
  length  = 5
  upper   = false
  special = false
}

locals {
  name   = "${var.project}-${var.environment}"
  suffix = random_string.suffix.result
  # Globally unique, alphanumeric-only names (storage accounts, key vaults).
  compact          = substr("${var.project}${var.environment}${local.suffix}", 0, 22)
  has_deployer_ips = length(var.deployer_ip_addresses) > 0

  # Known before the web app exists, so the Entra ID app registration can use it as a redirect URI.
  web_app_name     = "app-${local.name}-${local.suffix}"
  web_app_hostname = "${local.web_app_name}.azurewebsites.net"

  tags = merge({
    application = "real-estate-asset-management"
    environment = var.environment
    managed-by  = "terraform"
  }, var.tags)
}

# An existing resource group (shared with the Terraform state and the runners). infra/bootstrap gives the
# deployment identity its (scoped) rights on it.
data "azurerm_resource_group" "main" {
  name = var.resource_group_name
}

# Identity used by the web app for Key Vault references, Blob Storage (lease documents and
# the run-from-package zip). No keys or connection strings with secrets are stored in app settings.
resource "azurerm_user_assigned_identity" "app" {
  name                = "id-${local.name}-app"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name
  tags                = local.tags
}

resource "azurerm_log_analytics_workspace" "main" {
  name                = "log-${local.name}-${local.suffix}"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  tags                = local.tags
}
