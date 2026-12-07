locals {
  # These two modules use the older diagnostic settings shape (logs/metrics lists), not
  # log_groups/log_categories. With neither set, the setting has no categories and ARM
  # rejects it. A plan only emits metrics; the web app also has log categories.
  diagnostic_settings_plan = {
    to_law = {
      name                  = "send-to-law"
      workspace_resource_id = module.log_analytics.resource_id
      metrics               = [{ category = "AllMetrics" }]
    }
  }
  diagnostic_settings_web = {
    to_law = {
      name                  = "send-to-law"
      workspace_resource_id = module.log_analytics.resource_id
      logs = [
        { category_group = "allLogs" },
        { category_group = "audit", enabled = false }, # Azure adds this disabled group itself; declaring it avoids drift
      ]
      metrics = [{ category = "AllMetrics" }]
    }
  }
}

module "app_service_plan" {
  source  = "Azure/avm-res-web-serverfarm/azurerm"
  version = "2.1.0"

  name         = local.names.plan
  location     = var.location
  parent_id    = local.resource_group_id
  os_type      = "Linux"
  sku_name     = var.app_service_plan_sku
  worker_count = var.app_service_plan_worker_count
  # Zone balancing needs 2+ instances on Premium v3. Keep it off for the small lab plan.
  zone_balancing_enabled = var.app_service_plan_zone_balancing
  tags                   = var.tags

  diagnostic_settings = local.diagnostic_settings_plan
  enable_telemetry    = var.enable_telemetry
}

module "web_app" {
  source  = "Azure/avm-res-web-site/azurerm"
  version = "0.25.0"

  name                     = local.names.web_app
  location                 = var.location
  parent_id                = local.resource_group_id
  service_plan_resource_id = module.app_service_plan.resource_id
  kind                     = "webapp"
  os_type                  = "Linux"
  https_only               = true
  tags                     = var.tags

  # The browse-able site is controlled by this one variable (see Part 3 hardening step).
  public_network_access_enabled = var.web_public_network_access_enabled

  # Outbound: regional VNet integration into the delegated subnet.
  virtual_network_subnet_id = module.virtual_network.subnets["app_integration"].resource_id

  managed_identities = {
    user_assigned_resource_ids = [module.app_identity.resource_id]
  }

  site_config = {
    always_on              = true
    ftps_state             = "Disabled"
    minimum_tls_version    = "1.2"
    http2_enabled          = true
    vnet_route_all_enabled = true
    application_stack = {
      dotnet = {
        dotnet_version = "8.0"
      }
    }
  }

  # Route all outbound traffic through the VNet so Key Vault references reach the
  # private-endpoint-only vault. Azure switches the related routing flags on with it, so
  # declare them too or every plan shows drift.
  vnet_route_all_traffic                 = true
  vnet_application_traffic_enabled       = true
  virtual_network_backup_restore_enabled = true
  vnet_content_share_enabled             = true
  vnet_image_pull_enabled                = true

  # Identity used to resolve @Microsoft.KeyVault(...) references.
  key_vault_reference_identity = module.app_identity.resource_id

  app_settings = {
    # Resolved by App Service at runtime; the secret value never appears in Terraform outputs or app config.
    DEMO_API_KEY = "@Microsoft.KeyVault(VaultName=${local.names.key_vault};SecretName=${local.demo_secret_name})"
    # Selects which user-assigned identity the app uses with DefaultAzureCredential.
    AZURE_CLIENT_ID = module.app_identity.client_id
  }

  # Passwordless: the app signs in to SQL as its managed identity (see Part 3 step "grant database access").
  connection_strings = {
    sql = {
      name  = "Default"
      type  = "SQLAzure"
      value = "Server=tcp:${local.names.sql_server}.database.windows.net,1433;Database=${local.names.sql_database};Authentication=Active Directory Managed Identity;User Id=${module.app_identity.client_id};Encrypt=True;"
    }
  }

  # Inbound: private endpoint for the app.
  private_endpoints = {
    sites = {
      name                          = "pe-${local.names.web_app}"
      subnet_resource_id            = module.virtual_network.subnets["private_endpoints"].resource_id
      subresource_name              = "sites"
      private_dns_zone_resource_ids = [local.private_dns_zone_ids["web_app"]]
      tags                          = var.tags
    }
  }

  diagnostic_settings = local.diagnostic_settings_web
  enable_telemetry    = var.enable_telemetry

  # The Key Vault reference needs the secret to exist before the app resolves it.
  depends_on = [azapi_resource_action.demo_secret]
}
