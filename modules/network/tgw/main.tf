# Hub Transit Gateway, owned by the shared-network account and shared to the organization (ADR 0009, segmented by environment).
# NO default association/propagation: a new attachment reaches nothing until the hub associates it with ITS environment's route table.
# Each environment has its own table, and an attachment propagates only into its own table, so prod VPCs learn only prod CIDRs and
# non-prod VPCs only non-prod CIDRs. There is deliberately no prod <-> non-prod route.
locals {
  tags = merge(var.tags, { "managed-by" = "terraform" })
}

resource "aws_ec2_transit_gateway" "this" {
  #checkov:skip=CKV_AWS_331:attachments can only come from principals of the RAM share, which is limited to our organization (allow_external_principals=false); manual acceptance would block every new VPC on a human in the hub account (ADR 0009)
  description     = "${var.name} hub"
  amazon_side_asn = var.amazon_side_asn

  # Attachments come only from principals the RAM share allows (our organization), so auto-accept is safe here.
  auto_accept_shared_attachments  = "enable"
  default_route_table_association = "disable"
  default_route_table_propagation = "disable"
  dns_support                     = "enable"
  vpn_ecmp_support                = "enable"
  tags                            = merge(local.tags, { Name = "${var.name}-tgw" })

  # Destroying the hub detaches every VPC at once.
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_ec2_transit_gateway_route_table" "env" {
  for_each           = toset(var.route_table_environments)
  transit_gateway_id = aws_ec2_transit_gateway.this.id
  tags               = merge(local.tags, { Name = "${var.name}-${each.key}", environment = each.key })
}

# Done by the HUB account after a spoke has attached (an attachment is created in the spoke account, so this is a second apply).
resource "aws_ec2_transit_gateway_route_table_association" "this" {
  for_each                       = var.attachments
  transit_gateway_attachment_id  = each.value.attachment_id
  transit_gateway_route_table_id = aws_ec2_transit_gateway_route_table.env[each.value.environment].id
}

resource "aws_ec2_transit_gateway_route_table_propagation" "this" {
  for_each                       = var.attachments
  transit_gateway_attachment_id  = each.value.attachment_id
  transit_gateway_route_table_id = aws_ec2_transit_gateway_route_table.env[each.value.environment].id
}

# Transit gateway flow logs capture all traffic and take no traffic_type (that argument is only for ENI/subnet/VPC logs).
resource "aws_flow_log" "tgw" {
  transit_gateway_id       = aws_ec2_transit_gateway.this.id
  log_destination_type     = "s3"
  log_destination          = "${var.flow_log_bucket_arn}/flow-logs/"
  max_aggregation_interval = 60
  tags                     = merge(local.tags, { Name = "${var.name}-tgw-flow-logs" })
}

resource "aws_ram_resource_share" "tgw" {
  count                     = var.ram_share_enabled ? 1 : 0
  name                      = "${var.name}-tgw"
  allow_external_principals = false # never share outside the organization
  tags                      = local.tags

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_ram_resource_association" "tgw" {
  count              = var.ram_share_enabled ? 1 : 0
  resource_arn       = aws_ec2_transit_gateway.this.arn
  resource_share_arn = aws_ram_resource_share.tgw[0].arn
}

resource "aws_ram_principal_association" "tgw" {
  for_each           = var.ram_share_enabled ? toset(var.share_with_principals) : toset([])
  principal          = each.key
  resource_share_arn = aws_ram_resource_share.tgw[0].arn
}
