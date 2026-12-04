# One-time setup: a storage account for the main configuration's Terraform state.
#
# The main state holds generated secrets (database password, jumpbox password), so it is kept in an
# encrypted, Entra ID-only storage account with versioning, soft delete and a delete lock, instead of
# a local file. This bootstrap configuration's own state is tiny and holds no secrets, so it can stay
# local (or be committed to a private location of your choice).

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "azurerm" {
  subscription_id     = var.subscription_id
  storage_use_azuread = true
  features {}
}

variable "subscription_id" {
  description = "Azure subscription ID. Leave null to use ARM_SUBSCRIPTION_ID."
  type        = string
  default     = null
}

variable "location" {
  type    = string
  default = "eastus2"
}

variable "resource_group_name" {
  type    = string
  default = "rg-assetmgmt-tfstate"
}

variable "allowed_ip_addresses" {
  description = <<-EOT
    Public IPv4 addresses (no CIDR suffix) allowed to reach the state account: the machines and CI
    runners that run Terraform. When empty the account accepts connections from any network, but every
    request still needs an Entra ID identity with a data role on it (shared keys are disabled).
  EOT
  type        = list(string)
  default     = []
}

variable "state_admin_object_ids" {
  description = "Extra users, groups or CI service principals that run Terraform and need read/write access to state."
  type        = list(string)
  default     = []
}

variable "tags" {
  type    = map(string)
  default = { application = "real-estate-asset-management", purpose = "terraform-state", managed-by = "terraform" }
}

data "azurerm_client_config" "current" {}

resource "random_string" "suffix" {
  length  = 6
  upper   = false
  special = false
}

resource "azurerm_resource_group" "state" {
  name     = var.resource_group_name
  location = var.location
  tags     = var.tags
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
  tags                              = var.tags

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
  for_each             = toset(concat([data.azurerm_client_config.current.object_id], var.state_admin_object_ids))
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

output "backend_config" {
  description = "Save as infra/backend.hcl, then run: terraform -chdir=infra init -backend-config=backend.hcl"
  value       = <<-EOT
    resource_group_name  = "${azurerm_resource_group.state.name}"
    storage_account_name = "${azurerm_storage_account.state.name}"
    container_name       = "${azurerm_storage_container.state.name}"
    key                  = "assetmgmt.tfstate"
    use_azuread_auth     = true
  EOT
}
