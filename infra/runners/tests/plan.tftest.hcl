mock_provider "azurerm" {
  mock_data "azurerm_resource_group" {
    defaults = {
      id       = "/subscriptions/33333333-3333-3333-3333-333333333333/resourceGroups/rg-assetmgmt-prod"
      location = "eastus2"
    }
  }
}
mock_provider "tls" {}

variables {
  resource_group_name = "rg-assetmgmt-prod"
}

run "private_runners" {
  command = plan

  variables {
    runner_registration_token = "TESTTOKEN"
  }

  assert {
    condition     = length(azurerm_linux_virtual_machine.runner) == 2
    error_message = "Two runners by default."
  }
  assert {
    condition     = alltrue([for nic in azurerm_network_interface.runner : nic.ip_configuration[0].public_ip_address_id == null])
    error_message = "Runners must not have public IP addresses."
  }
  assert {
    condition     = azurerm_subnet.runners.default_outbound_access_enabled == false
    error_message = "Outbound traffic must go through the NAT gateway only."
  }
  assert {
    condition     = strcontains(base64decode(azurerm_linux_virtual_machine.runner[0].custom_data), "--labels \"assetmgmt-private\"")
    error_message = "Runners must register with the label the deployment jobs target."
  }
}

run "token_required_to_create_runners" {
  command = plan

  expect_failures = [azurerm_linux_virtual_machine.runner]
}
