variable "subscription_id" {
  description = "Azure subscription ID. Leave null to use ARM_SUBSCRIPTION_ID."
  type        = string
  default     = null
}

variable "resource_group_name" {
  description = "Existing resource group to deploy into (the one infra/bootstrap was given). Resources use its region."
  type        = string
}

variable "project" {
  type    = string
  default = "assetmgmt"
}

variable "environment" {
  type    = string
  default = "prod"
}

variable "github_repository" {
  description = "Repository the runners serve, as owner/name."
  type        = string
  default     = "slakhani10/assetmanagement"
}

variable "runner_registration_token" {
  description = <<-EOT
    Short-lived (1 hour) repository runner registration token. Only used when a runner VM is created;
    the Infrastructure workflow fetches a fresh one on every run.
  EOT
  type        = string
  sensitive   = true
  default     = ""
}

variable "runner_label" {
  description = "Label that deployment jobs target (runs-on: [self-hosted, <label>])."
  type        = string
  default     = "assetmgmt-private"
}

variable "runner_count" {
  description = "Number of runner VMs (each runs one job at a time)."
  type        = number
  default     = 2
}

variable "runner_size" {
  type    = string
  default = "Standard_B2s"
}

variable "vnet_address_space" {
  description = "Must not overlap the platform VNet (10.40.0.0/16 by default)."
  type        = string
  default     = "10.50.0.0/24"
}

variable "runner_subnet" {
  type    = string
  default = "10.50.0.0/26"
}

variable "tags" {
  type    = map(string)
  default = {}
}
