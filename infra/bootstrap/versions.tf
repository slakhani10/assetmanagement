# One-time setup, run by a person with Owner on the existing resource group (plus, unless
# register_resource_providers = false, the right to register resource providers on the subscription)
# and an Entra role that can grant Microsoft Graph permissions (Privileged Role Administrator or Global
# Administrator). Everything goes into one existing resource group. It creates what the GitHub
# workflows cannot (and should not be allowed to) create for themselves:
#
#   * the Terraform state storage account
#   * the GitHub Actions deployment identity (OIDC, no secrets) with rights on that group only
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

  # The deployment identity only has rights on the resource group, so it cannot register resource
  # providers. Register everything the platform needs here, once (needs subscription-level rights;
  # set register_resource_providers = false if a subscription admin has already registered them).
  resource_provider_registrations = var.register_resource_providers ? "core" : "none"
  resource_providers_to_register = var.register_resource_providers ? [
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
  ] : []

  features {}
}

data "azurerm_client_config" "current" {}
data "azuread_client_config" "current" {}
