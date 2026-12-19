mock_provider "aws" {
  mock_data "aws_ec2_transit_gateway" {
    defaults = { id = "tgw-0123456789abcdef0" }
  }
  mock_data "aws_region" {
    defaults = { region = "eu-central-1", name = "eu-central-1" }
  }
}

variables {
  name                = "staging"
  cidr_block          = "10.16.0.0/16"
  az_names            = ["eu-central-1a", "eu-central-1b", "eu-central-1c"]
  transit_gateway_id  = "tgw-0123456789abcdef0"
  flow_log_bucket_arn = "arn:aws:s3:::ztask-audit-archive-111111111111"
}

run "four_tiers_in_three_azs_all_twelve_cidrs_pinned_and_disjoint" {
  command = plan
  assert {
    condition = jsonencode({
      public  = { for az, x in aws_subnet.public : az => x.cidr_block }
      private = { for az, x in aws_subnet.private : az => x.cidr_block }
      data    = { for az, x in aws_subnet.data : az => x.cidr_block }
      tgw     = { for az, x in aws_subnet.tgw : az => x.cidr_block }
      }) == jsonencode({
      data    = { "eu-central-1a" = "10.16.100.0/24", "eu-central-1b" = "10.16.101.0/24", "eu-central-1c" = "10.16.102.0/24" }
      private = { "eu-central-1a" = "10.16.16.0/20", "eu-central-1b" = "10.16.32.0/20", "eu-central-1c" = "10.16.48.0/20" }
      public  = { "eu-central-1a" = "10.16.0.0/24", "eu-central-1b" = "10.16.1.0/24", "eu-central-1c" = "10.16.2.0/24" }
      tgw     = { "eu-central-1a" = "10.16.250.0/28", "eu-central-1b" = "10.16.250.16/28", "eu-central-1c" = "10.16.250.32/28" }
    })
    error_message = "all twelve subnet CIDRs are pinned: public 0-2, private /20 at 16-63, data 100-102, tgw /28s in 250.x: no overlap"
  }
}

run "reordering_az_input_never_changes_a_subnet_cidr" {
  command = plan
  variables {
    az_names = ["eu-central-1c", "eu-central-1a", "eu-central-1b"]
  }
  assert {
    condition     = aws_subnet.private["eu-central-1a"].cidr_block == "10.16.16.0/20" && aws_subnet.private["eu-central-1c"].cidr_block == "10.16.48.0/20" && aws_subnet.tgw["eu-central-1b"].cidr_block == "10.16.250.16/28"
    error_message = "AZ order in the input must not move any subnet (that would replace live subnets)"
  }
}

run "every_vpc_has_an_internet_gateway_and_a_default_route_to_it_from_public" {
  command = apply
  assert {
    condition     = aws_internet_gateway.this.vpc_id == aws_vpc.this.id && aws_route.public_internet.gateway_id == aws_internet_gateway.this.id && aws_route.public_internet.destination_cidr_block == "0.0.0.0/0"
    error_message = "IGW attached, public default route via the IGW"
  }
  assert {
    condition     = alltrue([for s in aws_subnet.public : !s.map_public_ip_on_launch])
    error_message = "public subnets must not auto-assign public IPs"
  }
}

run "one_nat_per_az_and_each_private_table_uses_the_nat_in_its_own_az" {
  command = apply
  assert {
    condition     = length(aws_nat_gateway.this) == 3 && length(aws_eip.nat) == 3 && toset(keys(aws_nat_gateway.this)) == toset(var.az_names)
    error_message = "three NAT gateways, one per AZ"
  }
  assert {
    condition     = alltrue([for az, r in aws_route.private_nat : r.nat_gateway_id == aws_nat_gateway.this[az].id && r.route_table_id == aws_route_table.private[az].id && r.destination_cidr_block == "0.0.0.0/0"])
    error_message = "each AZ's private table must default-route to the NAT in the SAME AZ"
  }
  assert {
    condition     = alltrue([for az, n in aws_nat_gateway.this : n.subnet_id == aws_subnet.public[az].id])
    error_message = "each NAT sits in the public subnet of its own AZ"
  }
}

run "data_tier_has_no_internet_route" {
  command = apply
  assert {
    condition     = alltrue([for r in aws_route.private_nat : r.route_table_id != aws_route_table.data.id]) && aws_route.public_internet.route_table_id != aws_route_table.data.id
    error_message = "no 0.0.0.0/0 route may be attached to the data route table"
  }
  assert {
    condition     = alltrue([for r in aws_route.tgw_data : r.destination_cidr_block != "0.0.0.0/0"])
    error_message = "the data table's only non-local route is to the TGW prefix, never a default route"
  }
}

run "vpc_attaches_to_the_shared_tgw_through_dedicated_subnets" {
  command = apply
  assert {
    condition     = aws_ec2_transit_gateway_vpc_attachment.this.transit_gateway_id == "tgw-0123456789abcdef0" && aws_ec2_transit_gateway_vpc_attachment.this.vpc_id == aws_vpc.this.id && aws_ec2_transit_gateway_vpc_attachment.this.dns_support == "enable"
    error_message = "attach this VPC to the hub TGW"
  }
  assert {
    condition     = toset(aws_ec2_transit_gateway_vpc_attachment.this.subnet_ids) == toset([for s in aws_subnet.tgw : s.id]) && length(aws_ec2_transit_gateway_vpc_attachment.this.subnet_ids) == 3
    error_message = "attachment uses exactly the three dedicated tgw subnets, one per AZ"
  }
}

run "every_route_table_that_carries_workloads_routes_the_vpc_supernet_to_the_tgw" {
  command = apply
  assert {
    condition     = length(aws_route.tgw_private) == 3 && alltrue([for k, r in aws_route.tgw_private : r.transit_gateway_id == "tgw-0123456789abcdef0" && r.destination_cidr_block == "10.0.0.0/8" && r.route_table_id == aws_route_table.private[split("|", k)[0]].id])
    error_message = "each private table (3) routes 10.0.0.0/8 to the TGW"
  }
  assert {
    condition     = aws_route.tgw_public["10.0.0.0/8"].route_table_id == aws_route_table.public.id && aws_route.tgw_data["10.0.0.0/8"].route_table_id == aws_route_table.data.id
    error_message = "public and data tables also route 10.0.0.0/8 to the TGW (return path for NAT/ALB and data tier)"
  }
  assert {
    condition     = alltrue([for r in aws_route.tgw_private : r.destination_cidr_block != "0.0.0.0/0"]) && alltrue([for rt in [aws_route.tgw_public["10.0.0.0/8"], aws_route.tgw_data["10.0.0.0/8"]] : rt.destination_cidr_block != "0.0.0.0/0"])
    error_message = "the TGW must never carry the default route"
  }
}

run "tgw_prefixes_are_configurable" {
  command = apply
  variables {
    tgw_destination_cidrs = ["10.0.0.0/8", "192.168.0.0/16"]
  }
  assert {
    condition     = length(aws_route.tgw_private) == 6 && length(aws_route.tgw_public) == 2 && length(aws_route.tgw_data) == 2
    error_message = "every prefix reaches every table"
  }
}

run "flow_logs_are_always_on_and_go_to_the_archive" {
  command = plan
  assert {
    condition     = aws_flow_log.this.traffic_type == "ALL" && aws_flow_log.this.log_destination_type == "s3" && aws_flow_log.this.log_destination == "arn:aws:s3:::ztask-audit-archive-111111111111/flow-logs/"
    error_message = "flow logs: ALL traffic to the archive under flow-logs/"
  }
}

run "gateway_endpoints_serve_every_route_table" {
  command = apply
  assert {
    condition     = toset(keys(aws_vpc_endpoint.gateway)) == toset(["s3", "dynamodb"]) && alltrue([for e in aws_vpc_endpoint.gateway : e.vpc_endpoint_type == "Gateway"]) && aws_vpc_endpoint.gateway["s3"].service_name == "com.amazonaws.eu-central-1.s3"
    error_message = "S3 and DynamoDB gateway endpoints in the VPC's region"
  }
  assert {
    condition     = toset(aws_vpc_endpoint.gateway["s3"].route_table_ids) == toset(concat([aws_route_table.public.id, aws_route_table.data.id], [for rt in aws_route_table.private : rt.id]))
    error_message = "attached to the public, data and all three private tables (free, keeps AWS traffic off the NAT and the internet)"
  }
}

run "interface_endpoints_only_when_requested" {
  command = plan
  assert {
    condition     = length(aws_vpc_endpoint.interface) == 0 && length(aws_security_group.endpoints) == 0
    error_message = "none unless requested (they cost per AZ per hour)"
  }
}

run "interface_endpoints_are_https_from_the_vpc_only_with_private_dns" {
  command = plan
  variables {
    interface_endpoints = ["ssm", "logs"]
  }
  assert {
    condition     = length(aws_vpc_endpoint.interface) == 2 && alltrue([for e in aws_vpc_endpoint.interface : e.private_dns_enabled])
    error_message = "two interface endpoints with private DNS"
  }
  assert {
    condition     = aws_vpc_security_group_ingress_rule.endpoints_https[0].cidr_ipv4 == "10.16.0.0/16" && aws_vpc_security_group_ingress_rule.endpoints_https[0].from_port == 443 && aws_vpc_security_group_ingress_rule.endpoints_https[0].to_port == 443
    error_message = "endpoint SG: 443 from the VPC CIDR only"
  }
}

run "rejects_fewer_or_more_than_three_azs" {
  command = plan
  variables {
    az_names = ["eu-central-1a", "eu-central-1b"]
  }
  expect_failures = [var.az_names]
}

run "rejects_duplicate_azs" {
  command = plan
  variables {
    az_names = ["eu-central-1a", "eu-central-1a", "eu-central-1b"]
  }
  expect_failures = [var.az_names]
}

run "rejects_non_slash_16_and_non_private_cidrs" {
  command = plan
  variables {
    cidr_block = "10.16.0.0/20"
  }
  expect_failures = [var.cidr_block]
}

run "rejects_a_default_route_to_the_tgw" {
  command = plan
  variables {
    tgw_destination_cidrs = ["0.0.0.0/0"]
  }
  expect_failures = [var.tgw_destination_cidrs]
}

run "rejects_a_bad_tgw_id" {
  command = plan
  variables {
    transit_gateway_id = "vpc-123"
  }
  expect_failures = [var.transit_gateway_id]
}

run "rejects_object_path_as_flow_log_bucket" {
  command = plan
  variables {
    flow_log_bucket_arn = "arn:aws:s3:::bucket/prefix"
  }
  expect_failures = [var.flow_log_bucket_arn]
}

run "data_tier_nacl_blocks_the_mesh_by_default_and_keeps_the_vpc_and_aws_apis_working" {
  command = apply
  assert {
    condition     = aws_network_acl_rule.data["ingress-110"].rule_action == "deny" && aws_network_acl_rule.data["ingress-110"].cidr_block == "10.0.0.0/8" && aws_network_acl_rule.data["egress-110"].rule_action == "deny" && aws_network_acl_rule.data["egress-110"].cidr_block == "10.0.0.0/8"
    error_message = "other VPCs (10.0.0.0/8) are denied both ways on the data tier"
  }
  assert {
    condition     = aws_network_acl_rule.data["ingress-100"].rule_number < aws_network_acl_rule.data["ingress-110"].rule_number && aws_network_acl_rule.data["egress-100"].rule_number < aws_network_acl_rule.data["egress-110"].rule_number && aws_network_acl_rule.data["ingress-100"].cidr_block == "10.16.0.0/16"
    error_message = "the VPC's own CIDR is allowed BEFORE the deny (NACL rules are evaluated in order), otherwise the VPC would block itself"
  }
  assert {
    condition     = aws_network_acl_rule.data["egress-120"].from_port == 443 && aws_network_acl_rule.data["egress-120"].to_port == 443 && aws_network_acl_rule.data["egress-110"].rule_number < aws_network_acl_rule.data["egress-120"].rule_number
    error_message = "outbound 443 to AWS APIs is allowed after the mesh deny, so it cannot leak to other VPCs"
  }
  assert {
    condition     = toset(aws_network_acl.data.subnet_ids) == toset([for s in aws_subnet.data : s.id])
    error_message = "the NACL covers exactly the data subnets"
  }
}

run "data_tier_mesh_access_is_opt_in" {
  command = apply
  variables {
    data_tier_mesh_access = true
  }
  assert {
    condition     = !contains(keys(aws_network_acl_rule.data), "ingress-110") && !contains(keys(aws_network_acl_rule.data), "egress-110")
    error_message = "opting in removes the mesh deny"
  }
}
