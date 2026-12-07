output "resource_group_name" {
  value = local.resource_group_name
}

output "virtual_network_id" {
  value = module.virtual_network.resource_id
}

output "private_dns_zone_ids" {
  value = local.private_dns_zone_ids
}
