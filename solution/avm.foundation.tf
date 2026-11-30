module "resource_group" {
  source  = "Azure/avm-res-resources-resourcegroup/azurerm"
  version = "0.5.0"

  name             = local.names.resource_group
  location         = var.location
  tags             = var.tags
  enable_telemetry = var.enable_telemetry
}

module "log_analytics" {
  source  = "Azure/avm-res-operationalinsights-workspace/azurerm"
  version = "0.7.0"

  name                                      = local.names.law
  location                                  = var.location
  parent_id                                 = module.resource_group.resource_id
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
  resource_group_name = module.resource_group.name
  tags                = var.tags
  enable_telemetry    = var.enable_telemetry
}
