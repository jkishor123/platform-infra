# Layout of the /16 (documented so addresses are predictable and never overlap):
#   public  : /24 at index 0..n-1        (x.x.0.0 ... )
#   private : /20 at index 1..n          (x.x.16.0, x.x.32.0, x.x.48.0)
#   data    : /24 at index 100..102      (x.x.100.0 ...), no default route: reaches other VPCs via the TGW and AWS via gateway endpoints only
#   tgw     : /28 at index 4000..4002    (x.x.250.0, .16, .32) for the Transit Gateway attachment ENIs
# AZs are SORTED so reordering the input never changes a subnet CIDR (that would replace live subnets).
data "aws_region" "this" {}

locals {
  azs        = sort(var.az_names)
  region     = data.aws_region.this.region
  tags       = merge(var.tags, { "managed-by" = "terraform", "vpc" = var.name })
  az_set     = toset(local.azs)
  tgw_routes = { for pair in setproduct(local.azs, var.tgw_destination_cidrs) : "${pair[0]}|${pair[1]}" => { az = pair[0], cidr = pair[1] } }
}

resource "aws_vpc" "this" {
  cidr_block           = var.cidr_block
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = merge(local.tags, { Name = var.name })
}

# Nothing is allowed through the default security group: workloads must use their own, explicit groups.
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id
  tags   = merge(local.tags, { Name = "${var.name}-default-DO-NOT-USE" })
}

# ---- subnets ----
resource "aws_subnet" "public" {
  for_each                = local.az_set
  vpc_id                  = aws_vpc.this.id
  availability_zone       = each.key
  cidr_block              = cidrsubnet(var.cidr_block, 8, index(local.azs, each.key))
  map_public_ip_on_launch = false # public IPs are assigned deliberately, never by default
  tags                    = merge(local.tags, { Name = "${var.name}-public-${each.key}", tier = "public" })
}

resource "aws_subnet" "private" {
  for_each          = local.az_set
  vpc_id            = aws_vpc.this.id
  availability_zone = each.key
  cidr_block        = cidrsubnet(var.cidr_block, 4, index(local.azs, each.key) + 1)
  tags              = merge(local.tags, { Name = "${var.name}-private-${each.key}", tier = "private" })
}

resource "aws_subnet" "data" {
  for_each          = toset(local.azs)
  vpc_id            = aws_vpc.this.id
  availability_zone = each.key
  cidr_block        = cidrsubnet(var.cidr_block, 8, 100 + index(local.azs, each.key))
  tags              = merge(local.tags, { Name = "${var.name}-data-${each.key}", tier = "data" })
}

# ---- internet ----
resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = merge(local.tags, { Name = var.name })
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  tags   = merge(local.tags, { Name = "${var.name}-public" })
}

resource "aws_route" "public_internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}

resource "aws_route_table_association" "public" {
  for_each       = aws_subnet.public
  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

resource "aws_eip" "nat" {
  for_each = local.az_set
  domain   = "vpc"
  tags     = merge(local.tags, { Name = "${var.name}-nat-${each.key}" })
}

resource "aws_nat_gateway" "this" {
  for_each      = local.az_set
  allocation_id = aws_eip.nat[each.key].id
  subnet_id     = aws_subnet.public[each.key].id
  tags          = merge(local.tags, { Name = "${var.name}-${each.key}" })
  depends_on    = [aws_internet_gateway.this]
}

# ---- private: one route table per AZ so per-AZ NAT keeps traffic in its zone ----
resource "aws_route_table" "private" {
  for_each = local.az_set
  vpc_id   = aws_vpc.this.id
  tags     = merge(local.tags, { Name = "${var.name}-private-${each.key}" })
}

resource "aws_route" "private_nat" {
  for_each               = local.az_set
  route_table_id         = aws_route_table.private[each.key].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.this[each.key].id # same AZ: an AZ outage never takes another AZ's egress down
}

resource "aws_route_table_association" "private" {
  for_each       = aws_subnet.private
  subnet_id      = each.value.id
  route_table_id = aws_route_table.private[each.key].id
}

# ---- data: isolated, no default route at all ----
resource "aws_route_table" "data" {
  vpc_id = aws_vpc.this.id
  tags   = merge(local.tags, { Name = "${var.name}-data" })
}

resource "aws_route_table_association" "data" {
  for_each       = aws_subnet.data
  subnet_id      = each.value.id
  route_table_id = aws_route_table.data.id
}

# ---- data-tier NACL: stateless, so return traffic is allowed explicitly. Blocks the mesh unless data_tier_mesh_access ----
resource "aws_network_acl" "data" {
  vpc_id     = aws_vpc.this.id
  subnet_ids = [for s in aws_subnet.data : s.id]
  tags       = merge(local.tags, { Name = "${var.name}-data" })
}

locals {
  data_nacl = merge(
    {
      "ingress-100" = { egress = false, number = 100, action = "allow", protocol = "-1", cidr = var.cidr_block, from = 0, to = 0 }
      "egress-100"  = { egress = true, number = 100, action = "allow", protocol = "-1", cidr = var.cidr_block, from = 0, to = 0 }
      # replies to AWS API / S3 calls made over 443 (gateway endpoint prefix lists are public addresses)
      "ingress-120" = { egress = false, number = 120, action = "allow", protocol = "tcp", cidr = "0.0.0.0/0", from = 1024, to = 65535 }
      "egress-120"  = { egress = true, number = 120, action = "allow", protocol = "tcp", cidr = "0.0.0.0/0", from = 443, to = 443 }
    },
    var.data_tier_mesh_access ? {} : {
      "ingress-110" = { egress = false, number = 110, action = "deny", protocol = "-1", cidr = "10.0.0.0/8", from = 0, to = 0 }
      "egress-110"  = { egress = true, number = 110, action = "deny", protocol = "-1", cidr = "10.0.0.0/8", from = 0, to = 0 }
    }
  )
}

resource "aws_network_acl_rule" "data" {
  for_each       = local.data_nacl
  network_acl_id = aws_network_acl.data.id
  egress         = each.value.egress
  rule_number    = each.value.number
  rule_action    = each.value.action
  protocol       = each.value.protocol
  cidr_block     = each.value.cidr
  from_port      = each.value.protocol == "-1" ? null : each.value.from
  to_port        = each.value.protocol == "-1" ? null : each.value.to
}

# ---- Transit Gateway: dedicated /28 subnets, attachment, and routes from every tier ----
resource "aws_subnet" "tgw" {
  for_each          = local.az_set
  vpc_id            = aws_vpc.this.id
  availability_zone = each.key
  cidr_block        = cidrsubnet(var.cidr_block, 12, 4000 + index(local.azs, each.key))
  tags              = merge(local.tags, { Name = "${var.name}-tgw-${each.key}", tier = "tgw" })
}

# The tgw subnets keep the implicit local route only: return traffic for the attachment uses the destination subnet's own table.
resource "aws_route_table" "tgw" {
  vpc_id = aws_vpc.this.id
  tags   = merge(local.tags, { Name = "${var.name}-tgw" })
}

resource "aws_route_table_association" "tgw" {
  for_each       = aws_subnet.tgw
  subnet_id      = each.value.id
  route_table_id = aws_route_table.tgw.id
}

# Looking the TGW up makes the plan fail early ("no matching transit gateway") when the hub is not visible to this account,
# i.e. the RAM share is missing or not active, instead of failing halfway through an apply on an unknown id.
data "aws_ec2_transit_gateway" "hub" {
  id = var.transit_gateway_id
}

resource "aws_ec2_transit_gateway_vpc_attachment" "this" {
  transit_gateway_id = data.aws_ec2_transit_gateway.hub.id
  vpc_id             = aws_vpc.this.id
  subnet_ids         = [for s in aws_subnet.tgw : s.id]
  dns_support        = "enable"
  tags               = merge(local.tags, { Name = var.name })
}

# Private and public: one table per AZ for private, one shared public table; data has its own.
resource "aws_route" "tgw_private" {
  for_each               = local.tgw_routes
  route_table_id         = aws_route_table.private[each.value.az].id
  destination_cidr_block = each.value.cidr
  transit_gateway_id     = var.transit_gateway_id
  depends_on             = [aws_ec2_transit_gateway_vpc_attachment.this]
}

resource "aws_route" "tgw_public" {
  for_each               = toset(var.tgw_destination_cidrs)
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = each.key
  transit_gateway_id     = var.transit_gateway_id
  depends_on             = [aws_ec2_transit_gateway_vpc_attachment.this]
}

resource "aws_route" "tgw_data" {
  for_each               = toset(var.tgw_destination_cidrs)
  route_table_id         = aws_route_table.data.id
  destination_cidr_block = each.key
  transit_gateway_id     = var.transit_gateway_id
  depends_on             = [aws_ec2_transit_gateway_vpc_attachment.this]
}

# ---- gateway endpoints (free): S3 and DynamoDB traffic stays off the NAT ----
# Attached to every route table (ADR 0009: "use endpoints wherever required"). Without a gateway_endpoint_policy they allow any
# S3/DynamoDB resource, including other accounts' buckets: restrict it for the CDE.
resource "aws_vpc_endpoint" "gateway" {
  for_each          = toset(["s3", "dynamodb"])
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${local.region}.${each.key}"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = concat([aws_route_table.public.id, aws_route_table.data.id], [for rt in aws_route_table.private : rt.id])
  policy            = var.gateway_endpoint_policy
  tags              = merge(local.tags, { Name = "${var.name}-${each.key}" })
}

# ---- optional interface endpoints ----
resource "aws_security_group" "endpoints" {
  count       = length(var.interface_endpoints) == 0 ? 0 : 1
  name        = "${var.name}-vpc-endpoints"
  description = "HTTPS from inside the VPC to interface endpoints"
  vpc_id      = aws_vpc.this.id
  tags        = merge(local.tags, { Name = "${var.name}-vpc-endpoints" })
}

resource "aws_vpc_security_group_ingress_rule" "endpoints_https" {
  count             = length(var.interface_endpoints) == 0 ? 0 : 1
  security_group_id = aws_security_group.endpoints[0].id
  cidr_ipv4         = var.cidr_block
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
  description       = "HTTPS from the VPC"
}

resource "aws_vpc_endpoint" "interface" {
  for_each            = toset(var.interface_endpoints)
  vpc_id              = aws_vpc.this.id
  service_name        = "com.amazonaws.${local.region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [for s in aws_subnet.private : s.id]
  security_group_ids  = [aws_security_group.endpoints[0].id]
  private_dns_enabled = true
  tags                = merge(local.tags, { Name = "${var.name}-${each.key}" })
}

# ---- flow logs: mandatory, to the write-once archive ----
resource "aws_flow_log" "this" {
  vpc_id                   = aws_vpc.this.id
  traffic_type             = "ALL"
  log_destination_type     = "s3"
  log_destination          = "${var.flow_log_bucket_arn}/flow-logs/"
  max_aggregation_interval = 60
  tags                     = merge(local.tags, { Name = "${var.name}-flow-logs" })
}
