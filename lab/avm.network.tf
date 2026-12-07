locals {
  # Reused on every module that supports the AVM diagnostic settings interface.
  diagnostic_settings = {
    to_law = {
      name                  = "send-to-law"
      workspace_resource_id = module.log_analytics.resource_id
    }
  }
}

module "virtual_network" {
  source  = "Azure/avm-res-network-virtualnetwork/azurerm"
  version = "0.23.0"

  name          = local.names.vnet
  location      = var.location
  parent_id     = local.resource_group_id
  address_space = [var.vnet_address_space]
  tags          = var.tags

  subnets = {
    app_integration = {
      name           = local.subnets.app_integration.name
      address_prefix = local.subnets.app_integration.address_prefix
      delegations = [{
        name = "web-serverfarms"
        service_delegation = {
          name = "Microsoft.Web/serverFarms"
        }
      }]
    }
    private_endpoints = {
      name           = local.subnets.private_endpoints.name
      address_prefix = local.subnets.private_endpoints.address_prefix
    }
  }

  diagnostic_settings = local.diagnostic_settings
  enable_telemetry    = var.enable_telemetry
}

# Private DNS zones. Skipped for any zone whose ID you pass in
# existing_private_dns_zone_ids (the hub-and-spoke / central DNS case).
locals {
  private_dns_zone_names = {
    key_vault = "privatelink.vaultcore.azure.net"
    sql       = "privatelink.database.windows.net"
    web_app   = "privatelink.azurewebsites.net"
  }

  private_dns_zones_to_create = {
    for key, name in local.private_dns_zone_names : key => name
    if !contains(keys(var.existing_private_dns_zone_ids), key)
  }
}

module "private_dns_zone" {
  source   = "Azure/avm-res-network-privatednszone/azurerm"
  version  = "0.6.0"
  for_each = local.private_dns_zones_to_create

  domain_name = each.value
  parent_id   = local.resource_group_id
  # Private DNS zones are global; location is only used for AVM telemetry.
  location = var.location
  tags     = var.tags

  virtual_network_links = {
    spoke = {
      name               = "link-${local.names.vnet}"
      virtual_network_id = module.virtual_network.resource_id
    }
  }

  enable_telemetry = var.enable_telemetry
}

locals {
  # Single lookup used by every private endpoint: existing (hub) zone or one created above.
  private_dns_zone_ids = {
    for key in keys(local.private_dns_zone_names) : key => (
      contains(keys(var.existing_private_dns_zone_ids), key)
      ? var.existing_private_dns_zone_ids[key]
      : module.private_dns_zone[key].resource_id
    )
  }
}
