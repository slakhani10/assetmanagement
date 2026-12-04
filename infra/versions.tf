terraform {
  required_version = ">= 1.6.0"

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
    time = {
      source  = "hashicorp/time"
      version = "~> 0.12"
    }
  }

  # State lives in Azure Storage (it contains generated passwords). infra/bootstrap creates the account;
  # save its backend_config output as backend.hcl, then: terraform init -backend-config=backend.hcl
  # State is encrypted at rest, versioned, accessed with Entra ID only and locked during runs.
  backend "azurerm" {}
}

provider "azurerm" {
  subscription_id = var.subscription_id

  # The deployment identity only has rights on its resource groups and can't register resource
  # providers; infra/bootstrap registers them once.
  resource_provider_registrations = "none"

  # Blob uploads (the app package) use Entra ID; the storage account has shared keys disabled.
  storage_use_azuread = true

  features {
    key_vault {
      purge_soft_delete_on_destroy    = false
      recover_soft_deleted_key_vaults = true
    }
  }
}
