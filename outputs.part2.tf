output "key_vault_uri" {
  value = module.key_vault.uri
}

output "sql_server_fqdn" {
  value = "${local.names.sql_server}.database.windows.net"
}
