resource "azurerm_virtual_network" "main" {
  name                = "vnet-${local.name}"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name
  address_space       = [var.vnet_address_space]
  tags                = local.tags
}

# ---------------------------------------------------------------- subnets

# Outbound traffic from the web app (VNet integration, route-all).
resource "azurerm_subnet" "app_integration" {
  name                            = "snet-app-integration"
  resource_group_name             = data.azurerm_resource_group.main.name
  virtual_network_name            = azurerm_virtual_network.main.name
  address_prefixes                = [var.subnets.app_integration]
  default_outbound_access_enabled = false

  delegation {
    name = "app-service"
    service_delegation {
      name    = "Microsoft.Web/serverFarms"
      actions = ["Microsoft.Network/virtualNetworks/subnets/action"]
    }
  }
}

# Private endpoints for the web app, Blob Storage and Key Vault.
resource "azurerm_subnet" "private_endpoints" {
  name                              = "snet-private-endpoints"
  resource_group_name               = data.azurerm_resource_group.main.name
  virtual_network_name              = azurerm_virtual_network.main.name
  address_prefixes                  = [var.subnets.private_endpoints]
  default_outbound_access_enabled   = false
  private_endpoint_network_policies = "Enabled"
}

# PostgreSQL Flexible Server is VNet-injected into this delegated subnet.
resource "azurerm_subnet" "postgres" {
  name                            = "snet-postgres"
  resource_group_name             = data.azurerm_resource_group.main.name
  virtual_network_name            = azurerm_virtual_network.main.name
  address_prefixes                = [var.subnets.postgres]
  default_outbound_access_enabled = false

  delegation {
    name = "postgres"
    service_delegation {
      name    = "Microsoft.DBforPostgreSQL/flexibleServers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_subnet" "jumpbox" {
  count                           = var.enable_jumpbox ? 1 : 0
  name                            = "snet-jumpbox"
  resource_group_name             = data.azurerm_resource_group.main.name
  virtual_network_name            = azurerm_virtual_network.main.name
  address_prefixes                = [var.subnets.jumpbox]
  default_outbound_access_enabled = false
}

resource "azurerm_subnet" "bastion" {
  count                = var.enable_jumpbox ? 1 : 0
  name                 = "AzureBastionSubnet" # name required by Azure
  resource_group_name  = data.azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = [var.subnets.bastion]
}

# ---------------------------------------------------------------- NAT gateway (egress only)
# The VNet has no inbound public exposure. A NAT gateway gives the app (and jumpbox) a fixed, egress-only
# public IP for things like OS/package updates. Nothing can initiate a connection in through it.

resource "azurerm_public_ip" "nat" {
  name                = "pip-${local.name}-nat"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = local.tags
}

resource "azurerm_nat_gateway" "main" {
  name                    = "ng-${local.name}"
  location                = data.azurerm_resource_group.main.location
  resource_group_name     = data.azurerm_resource_group.main.name
  sku_name                = "Standard"
  idle_timeout_in_minutes = 10
  tags                    = local.tags
}

resource "azurerm_nat_gateway_public_ip_association" "main" {
  nat_gateway_id       = azurerm_nat_gateway.main.id
  public_ip_address_id = azurerm_public_ip.nat.id
}

resource "azurerm_subnet_nat_gateway_association" "app_integration" {
  subnet_id      = azurerm_subnet.app_integration.id
  nat_gateway_id = azurerm_nat_gateway.main.id
}

resource "azurerm_subnet_nat_gateway_association" "jumpbox" {
  count          = var.enable_jumpbox ? 1 : 0
  subnet_id      = azurerm_subnet.jumpbox[0].id
  nat_gateway_id = azurerm_nat_gateway.main.id
}

# ---------------------------------------------------------------- network security groups

resource "azurerm_network_security_group" "app_integration" {
  name                = "nsg-${local.name}-app-integration"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name
  tags                = local.tags
}

resource "azurerm_network_security_group" "private_endpoints" {
  name                = "nsg-${local.name}-private-endpoints"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name
  tags                = local.tags

  security_rule {
    name                       = "allow-https-from-vnet"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefix      = "VirtualNetwork"
    source_port_range          = "*"
    destination_address_prefix = "*"
    destination_port_range     = "443"
  }

  security_rule {
    name                       = "deny-all-inbound"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_address_prefix      = "*"
    source_port_range          = "*"
    destination_address_prefix = "*"
    destination_port_range     = "*"
  }
}

resource "azurerm_network_security_group" "postgres" {
  name                = "nsg-${local.name}-postgres"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name
  tags                = local.tags

  security_rule {
    name                       = "allow-postgres-from-app"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefixes    = compact([var.subnets.app_integration, var.enable_jumpbox ? var.subnets.jumpbox : ""])
    source_port_range          = "*"
    destination_address_prefix = var.subnets.postgres
    destination_port_range     = "5432"
  }

  security_rule {
    name                       = "allow-postgres-intra-subnet"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "*"
    source_address_prefix      = var.subnets.postgres
    source_port_range          = "*"
    destination_address_prefix = var.subnets.postgres
    destination_port_range     = "*"
  }

  security_rule {
    # Only blocks other VNet sources; platform traffic (AzureLoadBalancer) keeps the default allow.
    name                       = "deny-other-vnet-inbound"
    priority                   = 4000
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_address_prefix      = "VirtualNetwork"
    source_port_range          = "*"
    destination_address_prefix = "*"
    destination_port_range     = "*"
  }
}

resource "azurerm_network_security_group" "jumpbox" {
  count               = var.enable_jumpbox ? 1 : 0
  name                = "nsg-${local.name}-jumpbox"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name
  tags                = local.tags

  security_rule {
    name                       = "allow-rdp-from-bastion"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefix      = var.subnets.bastion
    source_port_range          = "*"
    destination_address_prefix = "*"
    destination_port_range     = "3389"
  }

  security_rule {
    name                       = "deny-all-inbound"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_address_prefix      = "*"
    source_port_range          = "*"
    destination_address_prefix = "*"
    destination_port_range     = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "app_integration" {
  subnet_id                 = azurerm_subnet.app_integration.id
  network_security_group_id = azurerm_network_security_group.app_integration.id
}

resource "azurerm_subnet_network_security_group_association" "private_endpoints" {
  subnet_id                 = azurerm_subnet.private_endpoints.id
  network_security_group_id = azurerm_network_security_group.private_endpoints.id
}

resource "azurerm_subnet_network_security_group_association" "postgres" {
  subnet_id                 = azurerm_subnet.postgres.id
  network_security_group_id = azurerm_network_security_group.postgres.id
}

resource "azurerm_subnet_network_security_group_association" "jumpbox" {
  count                     = var.enable_jumpbox ? 1 : 0
  subnet_id                 = azurerm_subnet.jumpbox[0].id
  network_security_group_id = azurerm_network_security_group.jumpbox[0].id
}

# ---------------------------------------------------------------- optional hub peering

locals {
  # CI passes "" for "no hub" (e.g. a plan-only run before the runners exist).
  hub_vnet_id = var.hub_vnet_id == "" ? null : var.hub_vnet_id
  # /subscriptions/<sub>/resourceGroups/<rg>/providers/Microsoft.Network/virtualNetworks/<name>
  hub_vnet_parts = local.hub_vnet_id == null ? [] : split("/", local.hub_vnet_id)
}

resource "azurerm_virtual_network_peering" "spoke_to_hub" {
  count                        = local.hub_vnet_id == null ? 0 : 1
  name                         = "peer-${local.name}-to-hub"
  resource_group_name          = data.azurerm_resource_group.main.name
  virtual_network_name         = azurerm_virtual_network.main.name
  remote_virtual_network_id    = local.hub_vnet_id
  allow_virtual_network_access = true
  allow_forwarded_traffic      = true
  use_remote_gateways          = var.use_hub_gateway
}

# The hub side of the peering. Needs rights on the hub VNet; the deployment identity has them on the
# runners' VNet. Turn off with manage_hub_peering = false for a hub you don't manage (e.g. a corporate
# hub); then create this peering in the hub yourself.
resource "azurerm_virtual_network_peering" "hub_to_spoke" {
  count                        = local.hub_vnet_id != null && var.manage_hub_peering ? 1 : 0
  name                         = "peer-hub-to-${local.name}"
  resource_group_name          = local.hub_vnet_parts[4]
  virtual_network_name         = local.hub_vnet_parts[8]
  remote_virtual_network_id    = azurerm_virtual_network.main.id
  allow_virtual_network_access = true
  allow_forwarded_traffic      = true
  allow_gateway_transit        = var.use_hub_gateway
}
