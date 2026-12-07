variable "workload" {
  type        = string
  default     = "tflab"
  description = "Short workload name used in resource names (lowercase letters and numbers). The lab default makes every resource easy to recognize, and delete, in a shared subscription."
}

variable "environment" {
  type        = string
  default     = "sbx"
  description = "Environment short name: sbx (sandbox), dev, test, stg, qa or prod."
}

variable "location" {
  type        = string
  default     = "eastus"
  description = "Azure region for all resources. East US by default. Run preflight.ps1 first: it checks Azure SQL and App Service in this region."
}

variable "location_short" {
  type        = string
  default     = "eus"
  description = "Short region code used in resource names."
}

variable "resource_group_name" {
  type        = string
  default     = null
  description = <<-EOT
    Leave null and Terraform creates the resource group (rg-<workload>-<environment>-<region>-001). That needs
    permission to create resource groups on the subscription.
    Or set it to the name of a resource group that already exists, for example one your platform team created
    for you. Terraform then deploys into it and only reads it: it never creates, changes or deletes the group
    itself, and Contributor plus Role Based Access Control Administrator on that one group is enough.
  EOT

  validation {
    condition     = var.resource_group_name == null || length(trimspace(coalesce(var.resource_group_name, "x"))) > 0
    error_message = "Set resource_group_name to the exact name of an existing resource group, or remove the line to let Terraform create one."
  }
}

variable "enable_telemetry" {
  type        = bool
  default     = false
  description = <<-EOT
    AVM modules can send an anonymous usage deployment record to Microsoft (enabled by default in the modules).
    The lab turns it off because the record embeds a timestamp, so every plan shows ~30 in-place changes and
    hides real ones. Set to true if your organization wants to share usage; expect that plan noise.
  EOT
}

variable "register_resource_providers" {
  type        = bool
  default     = false
  description = <<-EOT
    false (default): Terraform registers no Azure resource providers, so it needs no subscription-level rights and
    a read-only plan identity works. preflight.ps1 lists any provider the lab needs that is not registered yet; a
    subscription Owner or Contributor registers it once (free): az provider register --namespace <name>.
    true: let the azurerm and azapi providers register what they need. Needs Contributor or Owner on the
    subscription, and the azurerm "core" set also includes providers this lab never uses.
  EOT
}

variable "tags" {
  type        = map(string)
  default     = {}
  description = "Tags applied to every resource that supports them."
}

# ---------------------------------------------------------------- Networking

variable "vnet_address_space" {
  type        = string
  default     = "10.50.0.0/24"
  description = "Spoke VNet address space. Lab default is small; in a landing zone this comes from IPAM and must not overlap the hub or on-premises."
}

variable "existing_private_dns_zone_ids" {
  type        = map(string)
  default     = {}
  description = <<-EOT
    Leave empty in the lab: zones are created in the lab resource group and linked to the spoke VNet.
    In a hub-and-spoke landing zone with central private DNS, supply the hub zone IDs instead and
    nothing is created. Keys: key_vault, sql, web_app.
  EOT

  validation {
    condition     = alltrue([for k in keys(var.existing_private_dns_zone_ids) : contains(["key_vault", "sql", "web_app"], k)])
    error_message = "Allowed keys are key_vault, sql and web_app."
  }
}

# ---------------------------------------------------------------------- Data

variable "sql_entra_admin_login" {
  type        = string
  description = "Display name or UPN of the Entra user/group that administers the SQL server (use a group in real life)."
}

variable "sql_entra_admin_object_id" {
  type        = string
  description = "Object ID of the Entra user/group that administers the SQL server."
}

variable "sql_database_sku_name" {
  type        = string
  default     = "Basic"
  description = "Lab default is the cheapest SKU. Example production value: GP_Gen5_2."
}

variable "sql_region" {
  type = object({
    location       = string
    location_short = string
  })
  default     = null
  description = <<-EOT
    Leave null: the SQL server is created in `location` with everything else.
    Set it only if preflight.ps1 says Azure SQL cannot create servers in `location` (a subscription-level
    regional restriction, common in East US). Only the SQL server moves; its private endpoint, DNS and the
    rest stay in `location`. Example: { location = "westus3", location_short = "wus3" }
  EOT
}

variable "key_vault_soft_delete_retention_days" {
  type        = number
  default     = 7
  description = "Days a deleted Key Vault stays recoverable (7 to 90, fixed at creation, free while soft-deleted). The lab uses the minimum so a deleted sandbox disappears quickly; production usually keeps 90."

  validation {
    condition     = var.key_vault_soft_delete_retention_days >= 7 && var.key_vault_soft_delete_retention_days <= 90 && floor(var.key_vault_soft_delete_retention_days) == var.key_vault_soft_delete_retention_days
    error_message = "Use a whole number of days from 7 to 90."
  }
}

variable "key_vault_purge_protection_enabled" {
  type        = bool
  default     = true
  description = <<-EOT
    Keep true: it is the production setting and many landing-zone policies require it. With it on, a deleted
    vault cannot be purged early; it is removed when the soft-delete retention ends, and the vault name is
    unique per deployment so it cannot block a redeploy. It cannot be turned off once on.
  EOT
}

variable "log_analytics_daily_cap_gb" {
  type        = number
  default     = 0.1
  description = "Daily ingestion cap for the Log Analytics workspace, in GB. 0.1 GB a day stays inside the free monthly allowance, so the lab's only usage-priced meter cannot run up a bill. Use -1 for no cap."

  validation {
    condition     = var.log_analytics_daily_cap_gb == -1 || var.log_analytics_daily_cap_gb >= 0.023
    error_message = "Use -1 (no cap) or at least 0.023 GB, the minimum Log Analytics accepts."
  }
}

# ----------------------------------------------------------------------- App

variable "app_service_plan_sku" {
  type        = string
  default     = "B1"
  description = "Lab default and the cheapest SKU that supports private endpoints and VNet integration (Free and Shared do not). If B1 has no quota or capacity in your region try B2, S1 or P0v3. Production example: P1v3."
}

variable "app_service_plan_worker_count" {
  type        = number
  default     = 1
  description = "Lab default is 1. Zone balancing needs at least 2 (3 recommended) on a Premium v3 plan."
}

variable "app_service_plan_zone_balancing" {
  type        = bool
  default     = false
  description = "Set to true for production on Premium v3."
}

variable "web_public_network_access_enabled" {
  type        = bool
  default     = true
  description = <<-EOT
    The lab keeps public access ON so attendees can browse the site without a VPN.
    The target state is false (private endpoint only). Flip it in Part 3's hardening step.
  EOT
}
