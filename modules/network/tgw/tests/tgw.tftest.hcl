mock_provider "aws" {
  mock_resource "aws_ec2_transit_gateway" {
    defaults = { arn = "arn:aws:ec2:eu-central-1:111111111111:transit-gateway/tgw-0abc" }
  }
  mock_resource "aws_ram_resource_share" {
    defaults = { arn = "arn:aws:ram:eu-central-1:111111111111:resource-share/abc" }
  }
}

variables {
  flow_log_bucket_arn   = "arn:aws:s3:::ztask-audit-archive-111111111111"
  share_with_principals = ["arn:aws:organizations::222222222222:organization/o-abc1234567"]
}

# first on purpose: it starts from empty state, so the share is never created and then destroyed (prevent_destroy would refuse that)
run "ram_switch_off_creates_no_share" {
  command = apply
  variables {
    ram_share_enabled = false
  }
  assert {
    condition     = length(aws_ram_resource_share.tgw) == 0 && length(aws_ram_resource_association.tgw) == 0 && length(aws_ram_principal_association.tgw) == 0
    error_message = "all RAM resources are skipped together"
  }
}

run "no_default_association_so_a_new_attachment_reaches_nothing_until_the_hub_places_it" {
  command = apply
  assert {
    condition     = aws_ec2_transit_gateway.this.default_route_table_association == "disable" && aws_ec2_transit_gateway.this.default_route_table_propagation == "disable"
    error_message = "default association/propagation would put every VPC in one table again (full mesh)"
  }
  assert {
    condition     = aws_ec2_transit_gateway.this.auto_accept_shared_attachments == "enable" && aws_ec2_transit_gateway.this.dns_support == "enable"
    error_message = "shared attachments auto-accepted (only org principals can attach), DNS support on"
  }
  assert {
    condition     = toset(keys(aws_ec2_transit_gateway_route_table.env)) == toset(["prod", "non-prod"])
    error_message = "one route table per environment"
  }
}

run "each_attachment_is_associated_with_and_propagates_into_only_its_own_environment_table" {
  command = apply
  variables {
    attachments = {
      "prod-core" = { attachment_id = "tgw-attach-0aaaaaaaaaaaaaaa1", environment = "prod" }
      "staging"   = { attachment_id = "tgw-attach-0bbbbbbbbbbbbbbb2", environment = "non-prod" }
      "sandbox"   = { attachment_id = "tgw-attach-0ccccccccccccccc3", environment = "non-prod" }
    }
  }
  assert {
    condition = alltrue([
      aws_ec2_transit_gateway_route_table_association.this["prod-core"].transit_gateway_route_table_id == aws_ec2_transit_gateway_route_table.env["prod"].id,
      aws_ec2_transit_gateway_route_table_association.this["staging"].transit_gateway_route_table_id == aws_ec2_transit_gateway_route_table.env["non-prod"].id,
      aws_ec2_transit_gateway_route_table_association.this["sandbox"].transit_gateway_route_table_id == aws_ec2_transit_gateway_route_table.env["non-prod"].id,
    ])
    error_message = "associations follow the environment"
  }
  assert {
    condition = alltrue([
      aws_ec2_transit_gateway_route_table_propagation.this["prod-core"].transit_gateway_route_table_id == aws_ec2_transit_gateway_route_table.env["prod"].id,
      aws_ec2_transit_gateway_route_table_propagation.this["staging"].transit_gateway_route_table_id == aws_ec2_transit_gateway_route_table.env["non-prod"].id,
      aws_ec2_transit_gateway_route_table_propagation.this["sandbox"].transit_gateway_route_table_id == aws_ec2_transit_gateway_route_table.env["non-prod"].id,
    ])
    error_message = "propagation follows the environment: a non-prod CIDR must never be learned by the prod table or the reverse"
  }
  assert {
    condition     = aws_ec2_transit_gateway_route_table.env["prod"].id != aws_ec2_transit_gateway_route_table.env["non-prod"].id
    error_message = "two distinct tables"
  }
}

run "rejects_an_attachment_in_an_unknown_environment" {
  command = plan
  variables {
    attachments = { "x" = { attachment_id = "tgw-attach-0aaaaaaaaaaaaaaa1", environment = "staging" } }
  }
  expect_failures = [var.attachments]
}

run "rejects_a_malformed_attachment_id" {
  command = plan
  variables {
    attachments = { "x" = { attachment_id = "vpc-123", environment = "prod" } }
  }
  expect_failures = [var.attachments]
}

run "share_stays_inside_the_organization" {
  command = apply
  assert {
    condition     = !aws_ram_resource_share.tgw[0].allow_external_principals
    error_message = "must never share outside the organization"
  }
  assert {
    condition     = aws_ram_resource_association.tgw[0].resource_arn == aws_ec2_transit_gateway.this.arn && length(aws_ram_principal_association.tgw) == 1
    error_message = "the TGW itself is the shared resource, with one principal association per principal"
  }
}

run "ou_and_account_principals_are_accepted" {
  command = apply
  variables {
    share_with_principals = ["arn:aws:organizations::222222222222:ou/o-abc1234567/ou-ab12-prod0001", "333333333333"]
  }
  assert {
    condition     = length(aws_ram_principal_association.tgw) == 2
    error_message = "OU ARN + account id"
  }
}

run "rejects_an_empty_share" {
  command = plan
  variables {
    share_with_principals = []
  }
  expect_failures = [var.share_with_principals]
}

run "rejects_arbitrary_principals" {
  command = plan
  variables {
    share_with_principals = ["*"]
  }
  expect_failures = [var.share_with_principals]
}

run "rejects_non_private_asn" {
  command = plan
  variables {
    amazon_side_asn = 7224
  }
  expect_failures = [var.amazon_side_asn]
}

run "hub_flow_logs_go_to_the_archive" {
  command = apply
  assert {
    condition     = aws_flow_log.tgw.traffic_type == null && aws_flow_log.tgw.log_destination_type == "s3" && aws_flow_log.tgw.log_destination == "arn:aws:s3:::ztask-audit-archive-111111111111/flow-logs/"
    error_message = "TGW flow logs go to the archive; no traffic_type (not valid for transit gateways)"
  }
}

run "rejects_an_object_path_as_flow_log_bucket" {
  command = plan
  variables {
    flow_log_bucket_arn = "arn:aws:s3:::bucket/prefix"
  }
  expect_failures = [var.flow_log_bucket_arn]
}
