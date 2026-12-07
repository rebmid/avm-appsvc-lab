module "key_vault" {
  source  = "Azure/avm-res-keyvault-vault/azurerm"
  version = "0.13.2"

  name      = local.names.key_vault
  location  = var.location
  parent_id = local.resource_group_id
  tenant_id = data.azurerm_client_config.current.tenant_id
  sku_name  = "standard"
  tags      = var.tags

  # Purge protection stays on (production setting, often required by policy). After a destroy the vault waits out
  # a short, free soft-delete period and disappears; its name is unique per deployment so it never blocks a redeploy.
  purge_protection_enabled   = var.key_vault_purge_protection_enabled
  soft_delete_retention_days = var.key_vault_soft_delete_retention_days

  # The AVM default is public access ON; we turn it off and rely on the private endpoint.
  public_network_access_enabled = false
  network_acls = {
    bypass         = "AzureServices"
    default_action = "Deny"
  }

  # Azure RBAC (not access policies): the web app's identity can read secrets, nothing else.
  role_assignments = {
    app_reads_secrets = {
      role_definition_id_or_name = "Key Vault Secrets User"
      principal_id               = module.app_identity.principal_id
      principal_type             = "ServicePrincipal"
    }
  }

  private_endpoints = {
    vault = {
      name                          = "pe-${local.names.key_vault}"
      subnet_resource_id            = module.virtual_network.subnets["private_endpoints"].resource_id
      subresource_name              = "vault"
      private_dns_zone_resource_ids = [local.private_dns_zone_ids["key_vault"]]
      tags                          = var.tags
    }
  }

  diagnostic_settings = local.diagnostic_settings
  enable_telemetry    = var.enable_telemetry
}

# Demo secret the web app reads through a Key Vault reference.
# It is written with the ARM control plane (azapi) rather than the data plane, so
# this works even though the vault has public network access disabled and the
# pipeline runner is not inside the VNet.
# ARM cannot delete secrets (DeleteNotSupported), so this is an action that only runs
# on apply: terraform destroy skips it and the secret goes away with the vault.
locals {
  demo_secret_name = "demo-api-key"
}

resource "random_password" "demo_secret" {
  length  = 32
  special = false
}

resource "azapi_resource_action" "demo_secret" {
  type        = "Microsoft.KeyVault/vaults/secrets@2023-07-01"
  resource_id = "${module.key_vault.resource_id}/secrets/${local.demo_secret_name}"
  method      = "PUT"
  when        = "apply"

  body = {
    properties = {}
  }
  sensitive_body = {
    properties = {
      value = random_password.demo_secret.result
    }
  }
}
