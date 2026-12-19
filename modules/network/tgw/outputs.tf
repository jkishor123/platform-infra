output "transit_gateway_id" {
  value = aws_ec2_transit_gateway.this.id
}

output "transit_gateway_arn" {
  value = aws_ec2_transit_gateway.this.arn
}

output "route_table_ids" {
  description = "Environment -> TGW route table id."
  value       = { for k, r in aws_ec2_transit_gateway_route_table.env : k => r.id }
}

output "resource_share_arn" {
  value = try(aws_ram_resource_share.tgw[0].arn, null)
}
