module "sql_server" {
  source  = "Azure/avm-res-sql-server/azurerm"
  version = "0.3.0"

  name                = local.names.sql_server
  location            = var.location
  resource_group_name = module.resource_group.name
  server_version      = "12.0"
  tags                = var.tags

  # Entra-only authentication: no SQL logins and no password to store or rotate.
  azuread_administrator = {
    login_username              = var.sql_entra_admin_login
    object_id                   = var.sql_entra_admin_object_id
    azuread_authentication_only = true
  }

  public_network_access_enabled = false

  databases = {
    app = {
      name     = local.names.sql_database
      sku_name = var.sql_database_sku_name
    }
  }

  private_endpoints = {
    sql = {
      name                          = "pe-${local.names.sql_server}"
      subnet_resource_id            = module.virtual_network.subnets["private_endpoints"].resource_id
      subresource_name              = "sqlServer"
      private_dns_zone_resource_ids = [local.private_dns_zone_ids["sql"]]
      tags                          = var.tags
    }
  }

  enable_telemetry = var.enable_telemetry
}
