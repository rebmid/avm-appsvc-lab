terraform {
  # Partial configuration: the storage account details are passed at init time
  # (-backend-config) so no environment-specific values are committed.
  backend "azurerm" {
    use_oidc         = true # GitHub Actions authenticates with OIDC, no secrets
    use_azuread_auth = true # state access uses Entra ID, not storage account keys
  }
}
