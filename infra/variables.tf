variable "subscription_id" {
  description = "Azure subscription ID to deploy into. Leave null to use ARM_SUBSCRIPTION_ID."
  type        = string
  default     = null
}

variable "location" {
  description = "Azure region."
  type        = string
  default     = "eastus2"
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
    When set, this spoke is peered to it and the private DNS zones are linked to it so on-premises /
    VPN users can reach the site. Create the reverse (hub -> spoke) peering in the hub.
  EOT
  type        = string
  default     = null
}

variable "use_hub_gateway" {
  description = "Use the hub's VPN/ExpressRoute gateway for the spoke (requires hub_vnet_id and a gateway in the hub)."
  type        = bool
  default     = false
}

variable "deployer_ip_addresses" {
  description = <<-EOT
    Public IPv4 addresses (no CIDR suffix) of the machine running Terraform. Terraform must write the
    app package to Blob Storage and secrets to Key Vault; these addresses are allowed through those two
    firewalls. Leave empty when running Terraform from inside the VNet (self-hosted runner / jumpbox),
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

variable "app_package_path" {
  description = "Path to the zip produced by scripts/build_package.sh."
  type        = string
  default     = "../dist/app.zip"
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
  description = <<-EOT
    Require Microsoft Entra ID sign-in for the whole site (App Service Authentication). Terraform creates
    the app registration, so whoever runs it needs permission to create app registrations in the tenant.
  EOT
  type        = bool
  default     = true
}

variable "app_user_object_ids" {
  description = <<-EOT
    Object IDs of the Entra ID users and/or security groups allowed to use the app (a group is easiest).
    With restrict_to_assigned_users = true, nobody else in the tenant can sign in.
  EOT
  type        = list(string)
  default     = []
}

variable "restrict_to_assigned_users" {
  description = "Only users/groups in app_user_object_ids may sign in. When false, anyone in your tenant can."
  type        = bool
  default     = true
}
