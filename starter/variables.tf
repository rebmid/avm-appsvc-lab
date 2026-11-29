variable "workload" {
  type        = string
  default     = "app"
  description = "Short workload name used in resource names (lowercase letters and numbers)."
}

variable "environment" {
  type        = string
  default     = "dev"
  description = "Environment short name: dev, test, stg, qa or prod."
}

variable "location" {
  type        = string
  default     = "eastus"
  description = "Azure region for all resources."
}

variable "location_short" {
  type        = string
  default     = "eus"
  description = "Short region code used in resource names."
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

# ----------------------------------------------------------------------- App

variable "app_service_plan_sku" {
  type        = string
  default     = "B1"
  description = "Lab default. Private endpoints and VNet integration need Basic or higher. Production example: P1v3."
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
