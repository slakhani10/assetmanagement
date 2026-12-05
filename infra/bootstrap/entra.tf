# Microsoft Entra ID app registration for signing in to the site, and who may sign in.
#
# Created here (by a person) rather than by the workflows: assigning users to an app needs the
# tenant-wide AppRoleAssignment.ReadWrite.All permission, which no CI identity should hold. The
# deployment identity is made an owner of this one app and given Application.ReadWrite.OwnedBy, which
# lets it set the redirect URI and the web app's federated credential on apps it owns, and nothing else.

locals {
  microsoft_graph_app_id = "00000003-0000-0000-c000-000000000000"
  graph_user_read_scope  = "e1fe6dd8-ba31-4d61-89e7-88639da4683d" # User.Read (delegated)
  default_access_role_id = "00000000-0000-0000-0000-000000000000" # "Default Access" when the app defines no roles
}

data "azuread_service_principal" "msgraph" {
  client_id = local.microsoft_graph_app_id
}

resource "azuread_application" "web" {
  count            = var.enable_entra_auth ? 1 : 0
  display_name     = "Asset Management (${var.environment})"
  sign_in_audience = "AzureADMyOrg" # your organisation only
  owners = [
    data.azuread_client_config.current.object_id,
    azurerm_user_assigned_identity.github.principal_id,
  ]

  web {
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

  lifecycle {
    # The platform configuration sets the redirect URI (it knows the web app's host name).
    ignore_changes = [web[0].redirect_uris]
  }
}

resource "azuread_service_principal" "web" {
  count                        = var.enable_entra_auth ? 1 : 0
  client_id                    = azuread_application.web[0].client_id
  app_role_assignment_required = var.restrict_to_assigned_users
  owners                       = [data.azuread_client_config.current.object_id]
}

resource "azuread_app_role_assignment" "users" {
  for_each            = var.enable_entra_auth ? toset(var.app_user_object_ids) : toset([])
  app_role_id         = local.default_access_role_id
  principal_object_id = each.value
  resource_object_id  = azuread_service_principal.web[0].object_id
}

# Let the deployment identity manage the apps it owns (this one), so the workflows can set the redirect
# URI and the federated credential.
resource "azuread_app_role_assignment" "github_owned_apps" {
  count               = var.enable_entra_auth ? 1 : 0
  app_role_id         = data.azuread_service_principal.msgraph.app_role_ids["Application.ReadWrite.OwnedBy"]
  principal_object_id = azurerm_user_assigned_identity.github.principal_id
  resource_object_id  = data.azuread_service_principal.msgraph.object_id
}

check "someone_can_sign_in" {
  assert {
    condition     = !(var.enable_entra_auth && var.restrict_to_assigned_users && length(var.app_user_object_ids) == 0)
    error_message = "Sign-in is restricted to assigned users but app_user_object_ids is empty, so nobody can use the app. Add a user or security group object ID."
  }
}
