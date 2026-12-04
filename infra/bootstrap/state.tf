# Terraform state for the runners and platform configurations. It holds generated secrets (database and
# jumpbox passwords), so: Entra ID access only, encrypted, versioned, soft delete, delete lock.

resource "random_string" "suffix" {
  length  = 6
  upper   = false
  special = false
}

resource "azurerm_resource_group" "state" {
  name     = var.state_resource_group_name
  location = var.location
  tags     = merge(var.tags, { purpose = "terraform-state" })
}

resource "azurerm_storage_account" "state" {
  name                              = "sttfstate${random_string.suffix.result}"
  resource_group_name               = azurerm_resource_group.state.name
  location                          = azurerm_resource_group.state.location
  account_tier                      = "Standard"
  account_replication_type          = "GZRS"
  account_kind                      = "StorageV2"
  min_tls_version                   = "TLS1_2"
  https_traffic_only_enabled        = true
  shared_access_key_enabled         = false # Entra ID only: access is granted by role, never by key
  default_to_oauth_authentication   = true
  allow_nested_items_to_be_public   = false
  infrastructure_encryption_enabled = true
  tags                              = merge(var.tags, { purpose = "terraform-state" })

  network_rules {
    default_action = length(var.allowed_ip_addresses) > 0 ? "Deny" : "Allow"
    bypass         = ["AzureServices"]
    ip_rules       = var.allowed_ip_addresses
  }

  blob_properties {
    versioning_enabled = true # every state write is kept; roll back a bad apply from a previous version
    delete_retention_policy {
      days = 30
    }
    container_delete_retention_policy {
      days = 30
    }
  }
}

resource "azurerm_storage_container" "state" {
  name                  = "tfstate"
  storage_account_id    = azurerm_storage_account.state.id
  container_access_type = "private"
}

resource "azurerm_role_assignment" "state_admins" {
  # Static keys: the GitHub identity's ID is only known after apply.
  for_each = merge(
    { deployer = data.azurerm_client_config.current.object_id, github = azurerm_user_assigned_identity.github.principal_id },
    { for id in var.state_admin_object_ids : id => id },
  )
  scope                = azurerm_storage_account.state.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = each.value
}

# Guard against deleting the account (and with it, the state) by accident.
resource "azurerm_management_lock" "state" {
  name       = "do-not-delete-terraform-state"
  scope      = azurerm_storage_account.state.id
  lock_level = "CanNotDelete"
  notes      = "Holds Terraform state for the asset management platform."
}
