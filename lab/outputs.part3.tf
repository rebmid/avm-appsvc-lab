output "web_app_name" {
  value = module.web_app.name
}

output "web_app_default_hostname" {
  value = "${module.web_app.name}.azurewebsites.net"
}

output "app_identity_name" {
  description = "Name of the managed identity to grant database access to (T-SQL step in the lab guide)."
  value       = local.names.identity
}
