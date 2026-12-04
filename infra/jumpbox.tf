# Azure Bastion + a Windows jumpbox with no public IP. Connect to the jumpbox through Bastion in the
# Azure portal and open the site in Microsoft Edge; it resolves to the app's private endpoint.
# Disable with enable_jumpbox = false if you reach the VNet through a hub VPN/ExpressRoute instead.

resource "random_password" "jumpbox" {
  count            = var.enable_jumpbox ? 1 : 0
  length           = 24
  special          = true
  override_special = "!#%*-_=+"
  min_lower        = 2
  min_upper        = 2
  min_numeric      = 2
  min_special      = 2
}

resource "azurerm_public_ip" "bastion" {
  count               = var.enable_jumpbox ? 1 : 0
  name                = "pip-${local.name}-bastion"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = local.tags
}

resource "azurerm_bastion_host" "main" {
  count               = var.enable_jumpbox ? 1 : 0
  name                = "bas-${local.name}"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name
  sku                 = "Basic"
  tags                = local.tags

  ip_configuration {
    name                 = "ipconfig"
    subnet_id            = azurerm_subnet.bastion[0].id
    public_ip_address_id = azurerm_public_ip.bastion[0].id
  }
}

resource "azurerm_network_interface" "jumpbox" {
  count               = var.enable_jumpbox ? 1 : 0
  name                = "nic-${local.name}-jumpbox"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name
  tags                = local.tags

  ip_configuration {
    name                          = "ipconfig"
    subnet_id                     = azurerm_subnet.jumpbox[0].id
    private_ip_address_allocation = "Dynamic"
  }
}

resource "azurerm_windows_virtual_machine" "jumpbox" {
  count                 = var.enable_jumpbox ? 1 : 0
  name                  = "vm-${var.project}-jump"
  computer_name         = "jumpbox"
  location              = data.azurerm_resource_group.main.location
  resource_group_name   = data.azurerm_resource_group.main.name
  size                  = var.jumpbox_size
  admin_username        = var.jumpbox_admin_username
  admin_password        = random_password.jumpbox[0].result
  network_interface_ids = [azurerm_network_interface.jumpbox[0].id]
  patch_mode            = "AutomaticByPlatform"
  secure_boot_enabled   = true
  vtpm_enabled          = true
  tags                  = local.tags

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
  }

  source_image_reference {
    publisher = "MicrosoftWindowsServer"
    offer     = "WindowsServer"
    sku       = "2022-datacenter-azure-edition"
    version   = "latest"
  }

  depends_on = [azurerm_subnet_nat_gateway_association.jumpbox]
}

# Shut the jumpbox down every evening to save cost; start it from the portal when needed.
resource "azurerm_dev_test_global_vm_shutdown_schedule" "jumpbox" {
  count                 = var.enable_jumpbox ? 1 : 0
  virtual_machine_id    = azurerm_windows_virtual_machine.jumpbox[0].id
  location              = data.azurerm_resource_group.main.location
  enabled               = true
  daily_recurrence_time = "1900"
  timezone              = "Eastern Standard Time"

  notification_settings {
    enabled = false
  }
}
