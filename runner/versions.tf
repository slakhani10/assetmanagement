# Self-hosted GitHub Actions runners in a private virtual network. The platform configuration peers its
# VNet with this one and links its private DNS zones here, so jobs on these runners reach the web app,
# Key Vault and Blob Storage over private endpoints; nothing in the platform needs a public endpoint.
#
# Applied by the "Deploy private GitHub runner" workflow from GitHub-hosted runners (it has to exist
# before the private runners do), into the existing resource group. Terraform only stages the runner
# software; the workflow registers each VM with a short-lived token through `az vm run-command`, so
# the token never reaches Terraform state, the saved plan or the VM model.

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

  # The deployment identity can't register resource providers; bootstrap did that.
  resource_provider_registrations = "none"

  features {}
}
