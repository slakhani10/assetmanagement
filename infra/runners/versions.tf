# Self-hosted GitHub Actions runners in a private virtual network. The platform configuration peers its
# VNet with this one and links its private DNS zones here, so jobs on these runners reach the web app,
# Key Vault and Blob Storage over private endpoints; nothing in the platform needs a public endpoint.
#
# Applied by the "Infrastructure" workflow from a GitHub-hosted runner (it has to exist before the
# private runners do), into the resource group created by infra/bootstrap.

terraform {
  required_version = ">= 1.7.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }

  backend "azurerm" {}
}

provider "azurerm" {
  subscription_id = var.subscription_id

  # The deployment identity can't register resource providers; infra/bootstrap did that.
  resource_provider_registrations = "none"

  features {}
}
