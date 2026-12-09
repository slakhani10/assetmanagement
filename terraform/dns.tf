# Private DNS zones so names like <app>.azurewebsites.net resolve to private endpoint IPs inside the VNet.

locals {
  private_dns_zones = {
    webapp   = "privatelink.azurewebsites.net"
    blob     = "privatelink.blob.core.windows.net"
    vault    = "privatelink.vaultcore.azure.net"
    postgres = "${local.name}-${local.suffix}.private.postgres.database.azure.com"
  }

  # The spoke VNet is always linked; the hub VNet too when provided (for VPN / on-prem resolution).
  dns_link_vnets = merge(
    { spoke = azurerm_virtual_network.main.id },
    local.hub_vnet_id == null ? {} : { hub = local.hub_vnet_id }
  )

  dns_links = {
    for pair in setproduct(keys(local.private_dns_zones), keys(local.dns_link_vnets)) :
    "${pair[0]}-${pair[1]}" => { zone = pair[0], vnet = pair[1] }
  }
}

resource "azurerm_private_dns_zone" "zones" {
  for_each            = local.private_dns_zones
  name                = each.value
  resource_group_name = data.azurerm_resource_group.main.name
  tags                = local.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "links" {
  for_each             = local.dns_links
  name                 = "link-${each.value.vnet}"
  private_dns_zone_id  = azurerm_private_dns_zone.zones[each.value.zone].id
  virtual_network_id   = local.dns_link_vnets[each.value.vnet]
  registration_enabled = false
  tags                 = local.tags
}
