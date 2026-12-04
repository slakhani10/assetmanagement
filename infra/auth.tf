# Microsoft Entra ID sign-in. Terraform registers the app in your tenant and lets App Service
# authenticate as it using the web app's managed identity (a federated credential), so there is no
# client secret to store, rotate or leak.

data "azuread_client_config" "current" {}

locals {
  microsoft_graph_app_id  = "00000003-0000-0000-c000-000000000000"
  graph_user_read_scope   = "e1fe6dd8-ba31-4d61-89e7-88639da4683d" # User.Read (delegated)
  default_access_role_id  = "00000000-0000-0000-0000-000000000000" # "Default Access" when the app defines no roles
  managed_identity_issuer = "https://login.microsoftonline.com/${data.azurerm_client_config.current.tenant_id}/v2.0"
}

resource "azuread_application" "web" {
  count            = var.enable_entra_auth ? 1 : 0
  display_name     = "Asset Management (${var.environment})"
  sign_in_audience = "AzureADMyOrg" # your organisation only
  owners           = [data.azuread_client_config.current.object_id]

  web {
    homepage_url  = "https://${local.web_app_hostname}"
    redirect_uris = ["https://${local.web_app_hostname}/.auth/login/aad/callback"]
    logout_url    = "https://${local.web_app_hostname}/.auth/logout"

    implicit_grant {
      id_token_issuance_enabled = true
    }
  }

  required_resource_access {
    resource_app_id = local.microsoft_graph_app_id
    resource_access {
      id   = local.graph_user_read_scope
      type = "Scope"
    }
  }
}

resource "azuread_service_principal" "web" {
  count                        = var.enable_entra_auth ? 1 : 0
  client_id                    = azuread_application.web[0].client_id
  app_role_assignment_required = var.restrict_to_assigned_users
  owners                       = [data.azuread_client_config.current.object_id]
}

# Trust the web app's user-assigned managed identity in place of a client secret.
resource "azuread_application_federated_identity_credential" "web_app" {
  count          = var.enable_entra_auth ? 1 : 0
  application_id = azuread_application.web[0].id
  display_name   = "app-service-managed-identity"
  description    = "Lets App Service Authentication on ${local.web_app_name} sign in with its managed identity."
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = local.managed_identity_issuer
  subject        = azurerm_user_assigned_identity.app.principal_id
}

# Users and groups allowed to sign in.
resource "azuread_app_role_assignment" "users" {
  for_each            = var.enable_entra_auth ? toset(var.app_user_object_ids) : toset([])
  app_role_id         = local.default_access_role_id
  principal_object_id = each.value
  resource_object_id  = azuread_service_principal.web[0].object_id
}

check "someone_can_sign_in" {
  assert {
    condition     = !(var.enable_entra_auth && var.restrict_to_assigned_users && length(var.app_user_object_ids) == 0)
    error_message = "Sign-in is restricted to assigned users but app_user_object_ids is empty, so nobody can use the app. Add a user or security group object ID."
  }
}
