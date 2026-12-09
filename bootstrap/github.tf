# The existing resource group everything lives in, and the identity the GitHub workflows deploy with.
#
# The workflows sign in to Azure with OpenID Connect: GitHub issues a short-lived token for a job, and
# Entra ID exchanges it for an Azure token because of the federated credential below. No secret is
# stored in GitHub. Only jobs running in the protected GitHub environment can sign in.

locals {
  name = "${var.project}-${var.environment}"

  # Roles the platform configuration assigns to itself (app identity, deployer). The deployment identity
  # may grant these and nothing else, so it cannot make itself or anyone else Owner.
  assignable_role_ids = {
    storage_blob_data_contributor = "ba92f5b4-2d11-453d-a403-e96b0029c9fe"
    key_vault_secrets_user        = "4633458b-17de-408a-b874-0445c86b69e6"
    key_vault_secrets_officer     = "b86a8fe4-44ce-4948-aee5-eccb2c155cd7"
  }
  assignable_role_list = join(", ", values(local.assignable_role_ids))

  # Azure ABAC condition: role assignments may only be written or deleted for the roles above.
  constrained_rbac_condition = <<-EOT
    (
     (
      !(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})
     )
     OR
     (
      @Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.assignable_role_list}}
     )
    )
    AND
    (
     (
      !(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})
     )
     OR
     (
      @Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.assignable_role_list}}
     )
    )
  EOT
}

data "azurerm_resource_group" "main" {
  name = var.resource_group_name
}

resource "azurerm_user_assigned_identity" "github" {
  name                = "id-${local.name}-github-deploy"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name
  tags                = var.tags
}

resource "azurerm_federated_identity_credential" "github" {
  for_each                  = toset(var.github_environments)
  name                      = "github-${replace(var.github_repository, "/", "-")}-${each.key}"
  user_assigned_identity_id = azurerm_user_assigned_identity.github.id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = "https://token.actions.githubusercontent.com"
  subject                   = "repo:${var.github_repository}:environment:${each.key}"
}

resource "azurerm_role_assignment" "github_contributor" {
  scope                = data.azurerm_resource_group.main.id
  role_definition_name = "Contributor"
  principal_id         = azurerm_user_assigned_identity.github.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "github_rbac_admin" {
  scope                = data.azurerm_resource_group.main.id
  role_definition_name = "Role Based Access Control Administrator"
  principal_id         = azurerm_user_assigned_identity.github.principal_id
  principal_type       = "ServicePrincipal"
  description          = "Assign only the data roles the platform needs (see condition)."
  condition_version    = "2.0"
  condition            = local.constrained_rbac_condition
}

# The identity lives in the resource group it is Contributor on, so without this it could add federated
# credentials to itself (letting other repositories or branches sign in as it). A read-only lock stops
# that; Contributor cannot remove locks. To change the identity later, remove the lock first (Owner).
resource "azurerm_management_lock" "github_identity" {
  name       = "deployment-identity-read-only"
  scope      = azurerm_user_assigned_identity.github.id
  lock_level = "ReadOnly"
  notes      = "Stops the GitHub deployment identity from changing who can sign in as it."
  depends_on = [azurerm_federated_identity_credential.github]
}
