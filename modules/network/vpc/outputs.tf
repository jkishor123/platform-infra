output "vpc_id" {
  value = aws_vpc.this.id
}

output "cidr_block" {
  value = aws_vpc.this.cidr_block
}

output "public_subnet_ids" {
  value = { for az, s in aws_subnet.public : az => s.id }
}

output "private_subnet_ids" {
  value = { for az, s in aws_subnet.private : az => s.id }
}

output "data_subnet_ids" {
  value = { for az, s in aws_subnet.data : az => s.id }
}

output "nat_gateway_ids" {
  value = { for az, n in aws_nat_gateway.this : az => n.id }
}

output "vpc_arn" {
  value = aws_vpc.this.arn
}

output "public_route_table_id" {
  value = aws_route_table.public.id
}

output "private_route_table_ids" {
  value = { for az, rt in aws_route_table.private : az => rt.id }
}

output "data_route_table_id" {
  value = aws_route_table.data.id
}

output "endpoint_security_group_id" {
  value = try(aws_security_group.endpoints[0].id, null)
}

output "tgw_subnet_ids" {
  value = { for az, s in aws_subnet.tgw : az => s.id }
}

output "tgw_attachment_id" {
  value = aws_ec2_transit_gateway_vpc_attachment.this.id
}
