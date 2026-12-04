# Plans the whole configuration against mocked providers (no Azure credentials needed):
#   terraform init -backend=false && terraform test

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "11111111-1111-1111-1111-111111111111"
      object_id       = "22222222-2222-2222-2222-222222222222"
      subscription_id = "33333333-3333-3333-3333-333333333333"
    }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/33333333-3333-3333-3333-333333333333/resourceGroups/rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-app"
      principal_id = "44444444-4444-4444-4444-444444444444"
      client_id    = "55555555-5555-5555-5555-555555555555"
    }
  }
  mock_resource "azurerm_key_vault_secret" {
    defaults = {
      versionless_id = "https://kv.vault.azure.net/secrets/s"
    }
  }
  mock_resource "azurerm_storage_blob" {
    defaults = {
      url = "https://st.blob.core.windows.net/app-packages/app.zip"
    }
  }
}

mock_provider "azuread" {
  mock_data "azuread_client_config" {
    defaults = {
      object_id = "22222222-2222-2222-2222-222222222222"
    }
  }
  mock_resource "azuread_application" {
    defaults = {
      client_id = "66666666-6666-6666-6666-666666666666"
    }
  }
}

mock_provider "random" {}
mock_provider "time" {}

variables {
  app_package_path      = "tests/fixtures/app.zip"
  deployer_ip_addresses = ["203.0.113.10"]
  app_user_object_ids   = ["77777777-7777-7777-7777-777777777777"]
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
    condition     = azuread_service_principal.web[0].app_role_assignment_required
    error_message = "Only assigned users should be able to sign in."
  }
  assert {
    condition     = azuread_application_federated_identity_credential.web_app[0].audiences == tolist(["api://AzureADTokenExchange"])
    error_message = "The federated credential must use the token-exchange audience."
  }
  assert {
    condition     = azurerm_storage_account.main.shared_access_key_enabled == false && azurerm_key_vault.main.network_acls[0].default_action == "Deny"
    error_message = "Storage keys must be disabled and Key Vault must deny by default."
  }
  assert {
    condition     = length(azuread_app_role_assignment.users) == 1
    error_message = "Each listed user/group must be assigned."
  }
  assert {
    condition     = startswith(azurerm_linux_web_app.main.site_config[0].app_command_line, "python migrate.py && ")
    error_message = "Migrations must run before the web server starts."
  }
}

run "sign_in_can_be_disabled" {
  command = plan

  variables {
    enable_entra_auth   = false
    app_user_object_ids = []
  }

  assert {
    condition     = length(azurerm_linux_web_app.main.auth_settings_v2) == 0 && length(azuread_application.web) == 0
    error_message = "No sign-in resources when enable_entra_auth = false."
  }
}

run "warns_when_nobody_can_sign_in" {
  command = plan

  variables {
    app_user_object_ids = []
  }

  expect_failures = [check.someone_can_sign_in]
}
