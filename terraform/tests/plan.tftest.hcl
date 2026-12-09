# Plans the configuration against mocked providers (no Azure credentials needed):
#   terraform init -backend=false && terraform test

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "11111111-1111-1111-1111-111111111111"
      object_id       = "22222222-2222-2222-2222-222222222222"
      subscription_id = "33333333-3333-3333-3333-333333333333"
    }
  }
  mock_data "azurerm_resource_group" {
    defaults = {
      id       = "/subscriptions/33333333-3333-3333-3333-333333333333/resourceGroups/rg-assetmgmt-prod"
      location = "eastus2"
    }
  }
}

mock_provider "azuread" {
  mock_data "azuread_application" {
    defaults = {
      id        = "/applications/88888888-8888-8888-8888-888888888888"
      object_id = "88888888-8888-8888-8888-888888888888"
    }
  }
}

mock_provider "random" {}
mock_provider "time" {}

variables {
  resource_group_name = "rg-assetmgmt-prod"
  entra_app_client_id = "66666666-6666-6666-6666-666666666666"
}

run "private_site_with_entra_sign_in" {
  command = plan

  assert {
    condition     = azurerm_linux_web_app.main.public_network_access_enabled == false
    error_message = "The web app must not be publicly reachable."
  }
  assert {
    condition     = azurerm_linux_web_app.main.auth_settings_v2[0].require_authentication
    error_message = "Sign-in must be required."
  }
  assert {
    condition     = azurerm_linux_web_app.main.auth_settings_v2[0].active_directory_v2[0].client_secret_setting_name == "OVERRIDE_USE_MI_FIC_ASSERTION_CLIENTID"
    error_message = "Sign-in must use the managed identity, not a client secret."
  }
  assert {
    condition     = azurerm_linux_web_app.main.auth_settings_v2[0].active_directory_v2[0].client_id == var.entra_app_client_id
    error_message = "Sign-in must use the app registration from bootstrap/."
  }
  assert {
    condition     = azuread_application_federated_identity_credential.web_app[0].audiences == tolist(["api://AzureADTokenExchange"])
    error_message = "The federated credential must use the token-exchange audience."
  }
  assert {
    condition     = azuread_application_federated_identity_credential.web_app[0].application_id == "/applications/88888888-8888-8888-8888-888888888888"
    error_message = "The federated credential must be added to the bootstrap app registration."
  }
  assert {
    condition     = azurerm_storage_account.main.shared_access_key_enabled == false && azurerm_key_vault.main.network_acls[0].default_action == "Deny"
    error_message = "Storage keys must be disabled and Key Vault must deny by default."
  }
  assert {
    condition     = azurerm_storage_account.main.public_network_access == "Disabled" && azurerm_key_vault.main.public_network_access_enabled == false
    error_message = "With no deployer IPs (CI on private runners), Storage and Key Vault must have no public access."
  }
  assert {
    condition     = startswith(azurerm_linux_web_app.main.site_config[0].app_command_line, "python migrate.py && ")
    error_message = "Migrations must run before the web server starts."
  }
  assert {
    condition     = length(azurerm_virtual_network_peering.hub_to_spoke) == 0
    error_message = "No peering without a hub."
  }
}

run "peered_with_runner_network" {
  command = plan

  variables {
    hub_vnet_id = "/subscriptions/33333333-3333-3333-3333-333333333333/resourceGroups/rg-assetmgmt-prod/providers/Microsoft.Network/virtualNetworks/vnet-assetmgmt-prod-runners"
  }

  assert {
    condition     = azurerm_virtual_network_peering.hub_to_spoke[0].resource_group_name == "rg-assetmgmt-prod" && azurerm_virtual_network_peering.hub_to_spoke[0].virtual_network_name == "vnet-assetmgmt-prod-runners"
    error_message = "The hub side of the peering must be created in the runners' VNet."
  }
  assert {
    condition     = length(azurerm_private_dns_zone_virtual_network_link.links) == 8
    error_message = "All four private DNS zones must be linked to both VNets."
  }
}

run "sign_in_can_be_disabled" {
  command = plan

  variables {
    enable_entra_auth   = false
    entra_app_client_id = null
  }

  assert {
    condition     = length(azurerm_linux_web_app.main.auth_settings_v2) == 0 && length(azuread_application_federated_identity_credential.web_app) == 0
    error_message = "No sign-in resources when enable_entra_auth = false."
  }
}

run "sign_in_needs_the_app_registration" {
  command = plan

  variables {
    entra_app_client_id = null
  }

  expect_failures = [azurerm_linux_web_app.main]
}

# What the Deploy platform workflow could pass on a plan-only run before the runners exist, and when the
# ENTRA_APP_CLIENT_ID repository variable is not set.
run "empty_strings_from_ci_mean_unset" {
  command = plan

  variables {
    hub_vnet_id         = ""
    enable_entra_auth   = false
    entra_app_client_id = ""
  }

  assert {
    condition     = length(azurerm_virtual_network_peering.spoke_to_hub) == 0 && length(azurerm_virtual_network_peering.hub_to_spoke) == 0
    error_message = "An empty hub_vnet_id must mean no peering."
  }
  assert {
    condition     = length(azurerm_linux_web_app.main.auth_settings_v2) == 0
    error_message = "An empty client ID with sign-in off must build no sign-in settings."
  }
}

run "empty_client_id_with_sign_in_on_is_an_error" {
  command = plan

  variables {
    entra_app_client_id = ""
  }

  expect_failures = [azurerm_linux_web_app.main]
}
