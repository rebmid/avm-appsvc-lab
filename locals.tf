data "azurerm_client_config" "current" {}

# Short random suffix for globally unique names (Key Vault, SQL server, web app).
resource "random_string" "suffix" {
  length  = 4
  upper   = false
  special = false
}

locals {
  name_core = "${var.workload}-${var.environment}-${var.location_short}"
  suffix    = random_string.suffix.result

  # The SQL server follows `location` unless sql_region says otherwise (see variables.tf).
  sql_location       = var.sql_region == null ? var.location : var.sql_region.location
  sql_location_short = var.sql_region == null ? var.location_short : var.sql_region.location_short

  names = {
    resource_group = "rg-${local.name_core}-001"
    vnet           = "vnet-${local.name_core}-001"
    # A deleted Log Analytics workspace keeps its name reserved for 14 days, so the name carries the
    # random suffix: destroy and redeploy never collides with the soft-deleted one.
    law          = "law-${local.name_core}-${local.suffix}"
    identity     = "id-${local.name_core}-001"
    key_vault    = "kv-${var.workload}-${var.environment}-${local.suffix}"
    sql_server   = "sql-${var.workload}-${var.environment}-${local.sql_location_short}-${local.suffix}"
    sql_database = "sqldb-${var.workload}"
    plan         = "asp-${local.name_core}-001"
    web_app      = "app-${local.name_core}-${local.suffix}"
  }

  # Carve two /27 subnets out of the address space with cidrsubnet().
  subnets = {
    app_integration = {
      name           = "snet-app-integration"
      address_prefix = cidrsubnet(var.vnet_address_space, 3, 0)
    }
    private_endpoints = {
      name           = "snet-private-endpoints"
      address_prefix = cidrsubnet(var.vnet_address_space, 3, 1)
    }
  }
}
