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
  mock_data "azuread_client_config" {
    defaults = {
      object_id = "22222222-2222-2222-2222-222222222222"
    }
  }
  mock_data "azuread_service_principal" {
    defaults = {
      object_id    = "99999999-9999-9999-9999-999999999999"
      app_role_ids = { "Application.ReadWrite.OwnedBy" = "18a4783c-866b-4cc7-a460-3d5e5662c884" }
    }
  }
}
mock_provider "random" {}

variables {
  resource_group_name = "rg-assetmgmt-prod"
  app_user_object_ids = ["77777777-7777-7777-7777-777777777777"]
}

run "github_identity_is_scoped" {
  command = plan

  assert {
    condition = toset([for c in azurerm_federated_identity_credential.github : c.subject]) == toset([
      "repo:slakhani10/assetmanagement:environment:azure-preview",
      "repo:slakhani10/assetmanagement:environment:azure-production",
    ])
    error_message = "Only jobs in this repository's azure-preview and azure-production environments may sign in."
  }
  assert {
    condition     = alltrue([for c in azurerm_federated_identity_credential.github : c.issuer == "https://token.actions.githubusercontent.com"])
    error_message = "The identity must trust GitHub's OIDC issuer."
  }
  assert {
    condition     = azurerm_role_assignment.github_contributor.scope == "/subscriptions/33333333-3333-3333-3333-333333333333/resourceGroups/rg-assetmgmt-prod"
    error_message = "Contributor only on the existing resource group."
  }
  assert {
    condition     = azurerm_role_assignment.github_rbac_admin.scope == azurerm_role_assignment.github_contributor.scope
    error_message = "Role assignment rights only on the existing resource group."
  }
  assert {
    condition     = azurerm_storage_account.state.resource_group_name == "rg-assetmgmt-prod" && azurerm_storage_account.state.location == "eastus2"
    error_message = "State storage goes into the existing resource group and its region."
  }
  assert {
    condition     = azurerm_management_lock.github_identity.lock_level == "ReadOnly"
    error_message = "The deployment identity must not be able to add federated credentials to itself."
  }
  assert {
    condition = alltrue([for id in ["ba92f5b4-2d11-453d-a403-e96b0029c9fe", "4633458b-17de-408a-b874-0445c86b69e6", "b86a8fe4-44ce-4948-aee5-eccb2c155cd7"] :
    strcontains(azurerm_role_assignment.github_rbac_admin.condition, id)])
    error_message = "The RBAC admin condition must allow exactly the platform's data roles."
  }
  assert {
    condition     = azurerm_role_assignment.github_rbac_admin.condition_version == "2.0" && !strcontains(azurerm_role_assignment.github_rbac_admin.condition, "8e3af657-a8ff-443c-a75c-2fe8c4bcb635")
    error_message = "The deployment identity must not be able to grant Owner."
  }
  assert {
    condition     = azuread_app_role_assignment.github_owned_apps[0].app_role_id == "18a4783c-866b-4cc7-a460-3d5e5662c884"
    error_message = "The deployment identity gets Application.ReadWrite.OwnedBy only."
  }
  assert {
    condition     = length(azuread_app_role_assignment.users) == 1 && azuread_service_principal.web[0].app_role_assignment_required
    error_message = "Only assigned users may sign in."
  }
  assert {
    condition     = azurerm_storage_account.state.shared_access_key_enabled == false
    error_message = "State storage must be Entra ID only."
  }
}

run "warns_when_nobody_can_sign_in" {
  command = plan

  variables {
    app_user_object_ids = []
  }

  expect_failures = [check.someone_can_sign_in]
}
