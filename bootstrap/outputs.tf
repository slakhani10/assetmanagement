locals {
  # Not secret (OIDC needs no password), but kept as secrets like the other deployment repositories.
  github_secrets = {
    AZURE_CLIENT_ID       = azurerm_user_assigned_identity.github.client_id
    AZURE_TENANT_ID       = data.azurerm_client_config.current.tenant_id
    AZURE_SUBSCRIPTION_ID = data.azurerm_client_config.current.subscription_id
  }
  github_variables = {
    TFSTATE_RESOURCE_GROUP  = data.azurerm_resource_group.main.name
    TFSTATE_STORAGE_ACCOUNT = azurerm_storage_account.state.name
    TFSTATE_CONTAINER       = azurerm_storage_container.state.name
    PROJECT                 = var.project
    ENVIRONMENT_NAME        = var.environment
    ENTRA_APP_CLIENT_ID     = var.enable_entra_auth ? azuread_application.web[0].client_id : ""
  }
}

output "backend_config" {
  description = "Save as terraform/backend.hcl to run the platform configuration by hand: terraform -chdir=terraform init -backend-config=backend.hcl"
  value       = <<-EOT
    resource_group_name  = "${data.azurerm_resource_group.main.name}"
    storage_account_name = "${azurerm_storage_account.state.name}"
    container_name       = "${azurerm_storage_container.state.name}"
    key                  = "${data.azurerm_resource_group.main.name}.tfstate"
    use_azuread_auth     = true
  EOT
}

output "github_secrets" {
  description = "Repository secrets the workflows read (Settings → Secrets and variables → Actions → Secrets)."
  value       = local.github_secrets
}

output "github_variables" {
  description = "Repository variables the workflows read (Settings → Secrets and variables → Actions → Variables)."
  value       = local.github_variables
}

output "github_setup_commands" {
  description = "GitHub CLI commands that set the repository secrets and variables."
  value = join("\n", concat(
    [for k, v in local.github_secrets : "gh secret set ${k} --repo ${var.github_repository} --body '${v}'"],
    [for k, v in local.github_variables : "gh variable set ${k} --repo ${var.github_repository} --body '${v}'"],
  ))
}

output "entra_app_client_id" {
  value = var.enable_entra_auth ? azuread_application.web[0].client_id : null
}
