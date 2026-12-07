# The resource group: created here, or an existing one named in resource_group_name.
# With an existing group Terraform only reads it, so Contributor and Role Based Access Control
# Administrator on that one group are enough (no subscription-level rights).
data "azurerm_resource_group" "existing" {
  count = var.resource_group_name == null ? 0 : 1
  name  = var.resource_group_name
}

module "resource_group" {
  count   = var.resource_group_name == null ? 1 : 0
  source  = "Azure/avm-res-resources-resourcegroup/azurerm"
  version = "0.5.0"

  name             = local.names.resource_group
  location         = var.location
  tags             = var.tags
  enable_telemetry = var.enable_telemetry
}

# The module gained a count. This stops an environment created before resource_group_name existed
# from planning to replace its resource group.
moved {
  from = module.resource_group
  to   = module.resource_group[0]
}

locals {
  # Every other module uses these two, whichever way the group was provided.
  resource_group_id   = var.resource_group_name == null ? module.resource_group[0].resource_id : data.azurerm_resource_group.existing[0].id
  resource_group_name = var.resource_group_name == null ? module.resource_group[0].name : data.azurerm_resource_group.existing[0].name
}

# A group in another region than `location` still works (resources can live in any region), but it is
# usually a mistake and some Azure Policy initiatives require the two to match. A warning, not an error.
check "resource_group_region" {
  assert {
    condition = var.resource_group_name == null ? true : (
      lower(replace(data.azurerm_resource_group.existing[0].location, " ", "")) == lower(replace(var.location, " ", ""))
    )
    error_message = "The resource group is not in ${var.location}. Everything is still deployed to ${var.location}; check that is what you want."
  }
}

module "log_analytics" {
  source  = "Azure/avm-res-operationalinsights-workspace/azurerm"
  version = "0.7.0"

  name                                      = local.names.law
  location                                  = var.location
  parent_id                                 = local.resource_group_id
  log_analytics_workspace_retention_in_days = 30
  # Cost guard: the workspace is the lab's only usage-priced meter, so cap it. -1 removes the cap.
  log_analytics_workspace_daily_quota_gb = var.log_analytics_daily_cap_gb
  tags                                   = var.tags
  enable_telemetry                       = var.enable_telemetry
}

# One user-assigned identity for the web app. Creating it up front (instead of
# using the app's system identity) lets Key Vault RBAC exist before the app does,
# which avoids a circular dependency and RBAC propagation delays.
module "app_identity" {
  source  = "Azure/avm-res-managedidentity-userassignedidentity/azurerm"
  version = "0.6.0"

  name                = local.names.identity
  location            = var.location
  resource_group_name = local.resource_group_name
  tags                = var.tags
  enable_telemetry    = var.enable_telemetry
}
