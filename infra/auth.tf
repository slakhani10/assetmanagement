# Microsoft Entra ID sign-in. The app registration itself (and who may sign in) is created once by
# infra/bootstrap; assigning users needs tenant-wide rights that the deployment identity doesn't have.
# Here we only point it at this web app and let the web app's managed identity sign in as it through a
# federated credential, so there is no client secret to store, rotate or leak.

locals {
  # Sign-in resources are only built when there is an app registration to use; the web app's
  # precondition reports enable_entra_auth without entra_app_client_id as an error.
  entra_enabled = var.enable_entra_auth && (var.entra_app_client_id != null && var.entra_app_client_id != "")
}

data "azuread_application" "web" {
  count     = local.entra_enabled ? 1 : 0
  client_id = var.entra_app_client_id
}

resource "azuread_application_redirect_uris" "web" {
  count          = local.entra_enabled ? 1 : 0
  application_id = data.azuread_application.web[0].id
  type           = "Web"
  redirect_uris  = ["https://${local.web_app_hostname}/.auth/login/aad/callback"]
}

resource "azuread_application_federated_identity_credential" "web_app" {
  count          = local.entra_enabled ? 1 : 0
  application_id = data.azuread_application.web[0].id
  display_name   = "app-service-managed-identity"
  description    = "Lets App Service Authentication on ${local.web_app_name} sign in with its managed identity."
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://login.microsoftonline.com/${data.azurerm_client_config.current.tenant_id}/v2.0"
  subject        = azurerm_user_assigned_identity.app.principal_id
}
