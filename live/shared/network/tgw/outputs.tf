output "transit_gateway_id" {
  description = "Feed to every VPC stack as `transit_gateway_id`."
  value       = module.tgw.transit_gateway_id
}

output "route_table_ids" {
  value = module.tgw.route_table_ids
}

output "resource_share_arn" {
  value = module.tgw.resource_share_arn
}
