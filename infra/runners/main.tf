locals {
  name = "${var.project}-${var.environment}"
  tags = merge({
    application = "real-estate-asset-management"
    environment = var.environment
    purpose     = "github-runners"
    managed-by  = "terraform"
  }, var.tags)
}

data "azurerm_resource_group" "runners" {
  name = "rg-${local.name}-runners" # created by infra/bootstrap
}

resource "azurerm_virtual_network" "runners" {
  name                = "vnet-${local.name}-runners"
  location            = data.azurerm_resource_group.runners.location
  resource_group_name = data.azurerm_resource_group.runners.name
  address_space       = [var.vnet_address_space]
  tags                = local.tags
}

resource "azurerm_subnet" "runners" {
  name                            = "snet-runners"
  resource_group_name             = data.azurerm_resource_group.runners.name
  virtual_network_name            = azurerm_virtual_network.runners.name
  address_prefixes                = [var.runner_subnet]
  default_outbound_access_enabled = false
}

# Runners only make outbound connections (to GitHub, package registries and Azure); nothing comes in.
resource "azurerm_network_security_group" "runners" {
  name                = "nsg-${local.name}-runners"
  location            = data.azurerm_resource_group.runners.location
  resource_group_name = data.azurerm_resource_group.runners.name
  tags                = local.tags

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

resource "azurerm_subnet_network_security_group_association" "runners" {
  subnet_id                 = azurerm_subnet.runners.id
  network_security_group_id = azurerm_network_security_group.runners.id
}

resource "azurerm_public_ip" "nat" {
  name                = "pip-${local.name}-runners-nat"
  location            = data.azurerm_resource_group.runners.location
  resource_group_name = data.azurerm_resource_group.runners.name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = local.tags
}

resource "azurerm_nat_gateway" "runners" {
  name                = "ng-${local.name}-runners"
  location            = data.azurerm_resource_group.runners.location
  resource_group_name = data.azurerm_resource_group.runners.name
  sku_name            = "Standard"
  tags                = local.tags
}

resource "azurerm_nat_gateway_public_ip_association" "runners" {
  nat_gateway_id       = azurerm_nat_gateway.runners.id
  public_ip_address_id = azurerm_public_ip.nat.id
}

resource "azurerm_subnet_nat_gateway_association" "runners" {
  subnet_id      = azurerm_subnet.runners.id
  nat_gateway_id = azurerm_nat_gateway.runners.id
}

# ---------------------------------------------------------------- runner VMs

# Nobody needs to log in (there's no inbound path anyway); the key only satisfies Azure's requirement.
resource "tls_private_key" "runner" {
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "azurerm_network_interface" "runner" {
  count               = var.runner_count
  name                = "nic-${local.name}-runner-${count.index + 1}"
  location            = data.azurerm_resource_group.runners.location
  resource_group_name = data.azurerm_resource_group.runners.name
  tags                = local.tags

  ip_configuration {
    name                          = "ipconfig"
    subnet_id                     = azurerm_subnet.runners.id
    private_ip_address_allocation = "Dynamic"
  }
}

resource "azurerm_linux_virtual_machine" "runner" {
  count                           = var.runner_count
  name                            = "vm-${var.project}-runner-${count.index + 1}"
  location                        = data.azurerm_resource_group.runners.location
  resource_group_name             = data.azurerm_resource_group.runners.name
  size                            = var.runner_size
  admin_username                  = "runneradmin"
  disable_password_authentication = true
  network_interface_ids           = [azurerm_network_interface.runner[count.index].id]
  patch_mode                      = "AutomaticByPlatform"
  secure_boot_enabled             = true
  vtpm_enabled                    = true
  tags                            = local.tags

  admin_ssh_key {
    username   = "runneradmin"
    public_key = tls_private_key.runner.public_key_openssh
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
    disk_size_gb         = 64
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }

  boot_diagnostics {}

  custom_data = base64encode(templatefile("${path.module}/cloud-init.yaml.tftpl", {
    github_repository  = var.github_repository
    registration_token = var.runner_registration_token
    runner_label       = var.runner_label
  }))

  lifecycle {
    # The registration token changes on every run but is only needed when the VM is first created.
    # To rebuild a runner (e.g. for a newer image): terraform apply -replace='azurerm_linux_virtual_machine.runner[0]'
    ignore_changes = [custom_data]

    precondition {
      condition     = var.runner_registration_token != ""
      error_message = "runner_registration_token is required to create runner VMs (the Infrastructure workflow supplies it)."
    }
  }

  depends_on = [
    azurerm_subnet_nat_gateway_association.runners,
    azurerm_subnet_network_security_group_association.runners,
  ]
}
