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

  names = {
    resource_group = "rg-${local.name_core}-001"
    vnet           = "vnet-${local.name_core}-001"
    law            = "law-${local.name_core}-001"
    identity       = "id-${local.name_core}-001"
    key_vault      = "kv-${var.workload}-${var.environment}-${local.suffix}"
    sql_server     = "sql-${local.name_core}-${local.suffix}"
    sql_database   = "sqldb-${var.workload}"
    plan           = "asp-${local.name_core}-001"
    web_app        = "app-${local.name_core}-${local.suffix}"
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
