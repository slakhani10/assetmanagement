locals {
  github_variables = {
    AZURE_CLIENT_ID         = azurerm_user_assigned_identity.github.client_id
    AZURE_TENANT_ID         = data.azurerm_client_config.current.tenant_id
    AZURE_SUBSCRIPTION_ID   = data.azurerm_client_config.current.subscription_id
    RESOURCE_GROUP          = data.azurerm_resource_group.main.name
    TFSTATE_STORAGE_ACCOUNT = azurerm_storage_account.state.name
    PROJECT                 = var.project
    ENVIRONMENT_NAME        = var.environment
    ENTRA_APP_CLIENT_ID     = var.enable_entra_auth ? azuread_application.web[0].client_id : ""
  }
}

output "backend_config" {
  description = "Save as infra/backend.hcl to run the platform configuration by hand: terraform -chdir=infra init -backend-config=backend.hcl"
  value       = <<-EOT
    resource_group_name  = "${data.azurerm_resource_group.main.name}"
    storage_account_name = "${azurerm_storage_account.state.name}"
    container_name       = "${azurerm_storage_container.state.name}"
    key                  = "assetmgmt.tfstate"
    use_azuread_auth     = true
  EOT
}

output "github_variables" {
  description = "Repository variables the workflows read (Settings → Secrets and variables → Actions → Variables)."
  value       = local.github_variables
}

output "github_variables_commands" {
  description = "GitHub CLI commands that set all the repository variables."
  value       = join("\n", [for k, v in local.github_variables : "gh variable set ${k} --repo ${var.github_repository} --body '${v}'"])
}

output "entra_app_client_id" {
  value = var.enable_entra_auth ? azuread_application.web[0].client_id : null
}
