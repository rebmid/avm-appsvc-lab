output "resource_group_name" {
  value = module.resource_group.name
}

output "virtual_network_id" {
  value = module.virtual_network.resource_id
}

output "private_dns_zone_ids" {
  value = local.private_dns_zone_ids
}
