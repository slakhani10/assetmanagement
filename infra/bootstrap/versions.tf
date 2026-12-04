# One-time setup, run by a person with Owner on the subscription and an Entra role that can grant
# Microsoft Graph permissions (Privileged Role Administrator or Global Administrator). It creates
# everything the GitHub workflows cannot (and should not be allowed to) create for themselves:
#
#   * the Terraform state storage account
#   * the resource groups the platform and the runners live in
#   * the GitHub Actions deployment identity (OIDC, no secrets) with rights on those groups only
#   * the Microsoft Entra ID app registration used for sign-in, and who may sign in
#
# Its own state holds no secrets and can stay local; keep it somewhere safe or re-import if lost.

terraform {
  required_version = ">= 1.7.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.0"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.0"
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

  # The deployment identity only has rights on its resource groups, so it cannot register resource
  # providers. Register everything the platform needs here, once.
  resource_provider_registrations = "core"
  resource_providers_to_register = [
    "Microsoft.Compute",
    "Microsoft.DBforPostgreSQL",
    "Microsoft.Insights",
    "Microsoft.KeyVault",
    "Microsoft.ManagedIdentity",
    "Microsoft.Network",
    "Microsoft.OperationalInsights",
    "Microsoft.Storage",
    "Microsoft.Web",
    "Microsoft.DevTestLab",
  ]

  features {
    resource_group {
      prevent_deletion_if_contains_resources = true
    }
  }
}

data "azurerm_client_config" "current" {}
data "azuread_client_config" "current" {}
