variable "subscription_id" {
  description = "Azure subscription ID to deploy into. Leave null to use ARM_SUBSCRIPTION_ID."
  type        = string
  default     = null
}

variable "resource_group_name" {
  description = "Existing resource group to deploy into (the one infra/bootstrap was given), in the subscription above. Resources use its region."
  type        = string
}

variable "project" {
  description = "Short name used in resource names (lowercase letters and digits)."
  type        = string
  default     = "assetmgmt"

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{2,11}$", var.project))
    error_message = "project must be 3-12 lowercase letters/digits, starting with a letter."
  }
}

variable "environment" {
  description = "Environment name, e.g. dev, prod (lowercase letters/digits)."
  type        = string
  default     = "prod"

  validation {
    condition     = can(regex("^[a-z0-9]{2,8}$", var.environment))
    error_message = "environment must be 2-8 lowercase letters/digits."
  }
}

variable "tags" {
  description = "Tags applied to every resource."
  type        = map(string)
  default     = {}
}

# ----------------------------------------------------------------- network

variable "vnet_address_space" {
  description = "Address space of the private virtual network."
  type        = string
  default     = "10.40.0.0/16"
}

variable "subnets" {
  description = "Subnet CIDRs inside the virtual network."
  type = object({
    app_integration   = string
    private_endpoints = string
    postgres          = string
    jumpbox           = string
    bastion           = string
  })
  default = {
    app_integration   = "10.40.1.0/24"
    private_endpoints = "10.40.2.0/24"
    postgres          = "10.40.3.0/24"
    jumpbox           = "10.40.4.0/24"
    bastion           = "10.40.5.0/26"
  }
}

variable "hub_vnet_id" {
  description = <<-EOT
    Optional resource ID of an existing hub virtual network (with your VPN / ExpressRoute gateway).
    When set, the two networks are peered and the private DNS zones are linked to the hub, so machines
    there (the GitHub runners from infra/runners, or VPN users) reach the site over private endpoints.
  EOT
  type        = string
  default     = null
}

variable "manage_hub_peering" {
  description = "Also create the hub-to-spoke peering (needs rights on the hub VNet). Set false for a hub you don't manage."
  type        = bool
  default     = true
}

variable "use_hub_gateway" {
  description = "Use the hub's VPN/ExpressRoute gateway for the spoke (requires hub_vnet_id and a gateway in the hub)."
  type        = bool
  default     = false
}

variable "deployer_ip_addresses" {
  description = <<-EOT
    Public IPv4 addresses (no CIDR suffix) of the machine running Terraform. Terraform (and
    scripts/deploy_app.sh) must reach Blob Storage and Key Vault; these addresses are allowed through those
    two firewalls. Leave empty when running from inside the VNet (the self-hosted runners / jumpbox),
    in which case Storage and Key Vault public network access is fully disabled.
  EOT
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for ip in var.deployer_ip_addresses : can(regex("^\\d+\\.\\d+\\.\\d+\\.\\d+$", ip))])
    error_message = "deployer_ip_addresses must be plain IPv4 addresses, e.g. 203.0.113.10."
  }
}

# ----------------------------------------------------------------- compute / data

variable "app_service_sku" {
  description = "App Service plan SKU (must support VNet integration and private endpoints: B1+ / P0v3+)."
  type        = string
  default     = "P0v3"
}

variable "python_version" {
  description = "Python runtime version. Must match the version scripts/build_package.sh targets."
  type        = string
  default     = "3.12"
}

variable "postgres_sku" {
  description = "PostgreSQL Flexible Server SKU."
  type        = string
  default     = "B_Standard_B1ms"
}

variable "postgres_storage_mb" {
  description = "PostgreSQL storage size in MB."
  type        = number
  default     = 32768
}

variable "postgres_version" {
  description = "PostgreSQL major version."
  type        = string
  default     = "16"
}

variable "postgres_backup_retention_days" {
  description = "PostgreSQL backup retention in days (7-35)."
  type        = number
  default     = 14
}

variable "storage_replication_type" {
  description = "Replication for the lease document storage account (LRS, ZRS, GRS, GZRS)."
  type        = string
  default     = "ZRS"
}

# ----------------------------------------------------------------- access

variable "enable_jumpbox" {
  description = "Deploy Azure Bastion + a Windows jumpbox VM (no public IP) for browsing the private site."
  type        = bool
  default     = true
}

variable "jumpbox_size" {
  description = "Jumpbox VM size."
  type        = string
  default     = "Standard_B2ms"
}

variable "jumpbox_admin_username" {
  description = "Jumpbox local administrator name."
  type        = string
  default     = "azureadmin"
}

# ----------------------------------------------------------------- sign-in (Microsoft Entra ID)

variable "enable_entra_auth" {
  description = "Require Microsoft Entra ID sign-in for the whole site (App Service Authentication). Needs entra_app_client_id."
  type        = bool
  default     = true
}

variable "entra_app_client_id" {
  description = <<-EOT
    Client ID of the sign-in app registration created by infra/bootstrap (its entra_app_client_id output).
    This configuration sets the app's redirect URI and lets the web app's managed identity sign in as it.
  EOT
  type        = string
  default     = null
}
