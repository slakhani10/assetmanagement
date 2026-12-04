variable "subscription_id" {
  description = "Azure subscription ID. Leave null to use ARM_SUBSCRIPTION_ID."
  type        = string
  default     = null
}

variable "location" {
  type    = string
  default = "eastus2"
}

variable "project" {
  description = "Must match the main configuration's project."
  type        = string
  default     = "assetmgmt"
}

variable "environment" {
  description = "Must match the main configuration's environment."
  type        = string
  default     = "prod"
}

variable "tags" {
  type    = map(string)
  default = { application = "real-estate-asset-management", managed-by = "terraform" }
}

# ----------------------------------------------------------------- state

variable "state_resource_group_name" {
  type    = string
  default = "rg-assetmgmt-tfstate"
}

variable "allowed_ip_addresses" {
  description = <<-EOT
    Public IPv4 addresses allowed to reach the state account. Leave empty when using the GitHub
    workflows: GitHub-hosted runners have changing addresses. Access always requires an Entra ID
    identity with a data role on the account (shared keys are disabled).
  EOT
  type        = list(string)
  default     = []
}

variable "state_admin_object_ids" {
  description = "Extra people or groups who run Terraform by hand and need read/write access to state."
  type        = list(string)
  default     = []
}

# ----------------------------------------------------------------- GitHub Actions

variable "github_repository" {
  description = "Repository whose workflows may deploy, as owner/name."
  type        = string
  default     = "slakhani10/assetmanagement"
}

variable "github_environment" {
  description = <<-EOT
    GitHub environment the deployment jobs run in. Only jobs in this environment can sign in to Azure,
    so protect it (required reviewers, main branch only) in the repository settings.
  EOT
  type        = string
  default     = "production"
}

# ----------------------------------------------------------------- sign-in

variable "enable_entra_auth" {
  description = "Create the Entra ID app registration used to require sign-in on the site."
  type        = bool
  default     = true
}

variable "app_user_object_ids" {
  description = "Object IDs of the users and/or security groups allowed to use the app (a group is easiest)."
  type        = list(string)
  default     = []
}

variable "restrict_to_assigned_users" {
  description = "Only users/groups in app_user_object_ids may sign in. When false, anyone in your tenant can."
  type        = bool
  default     = true
}
