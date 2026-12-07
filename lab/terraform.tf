terraform {
  required_version = ">= 1.16"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.21"
    }
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.4"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    modtm = {
      source  = "Azure/modtm"
      version = "~> 0.3"
    }
  }

  # Part 4 adds an azurerm backend (remote state in a storage account).
}

# The subscription is supplied with the ARM_SUBSCRIPTION_ID environment variable
# so nothing environment-specific is committed to the repo.
provider "azurerm" {
  features {}
  # Registering resource providers is a subscription-level action. Off by default (see the variable), so
  # rights on one resource group are enough and a read-only plan identity does not fail at startup.
  resource_provider_registrations = var.register_resource_providers ? "core" : "none"
  storage_use_azuread             = true
}

provider "azapi" {
  skip_provider_registration = !var.register_resource_providers
}
