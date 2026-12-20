mock_provider "aws" {}

variables {
  name        = "orders-api"
  vpc_id      = "vpc-0123456789abcdef0"
  description = "Orders API tasks"
  owner       = "shop-team"
  cost_center = "cc-platform"
  environment = "sandbox"
}

run "default_group_allows_nothing_in_and_nothing_out" {
  command = plan
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.this) == 0 && length(aws_vpc_security_group_egress_rule.this) == 0
    error_message = "no rule resources by default: the group denies all inbound AND all outbound traffic (no allow-all egress rule is created)"
  }
  assert {
    condition     = aws_security_group.this.name_prefix == "orders-api-" && aws_security_group.this.revoke_rules_on_delete == false
    error_message = "name prefix, so the group can be replaced without downtime"
  }
}

run "required_tags_are_always_present_and_cannot_be_overridden" {
  command = plan
  variables {
    pci_scope = true
    tags      = { owner = "someone-else", env = "prod", team = "shop" }
  }
  assert {
    condition     = output.tags == { owner = "shop-team", "cost-center" = "cc-platform", env = "sandbox", "pci-scope" = "true", "managed-by" = "terraform", team = "shop" }
    error_message = "owner, cost-center, env, pci-scope and managed-by come from the inputs; caller tags only add"
  }
}

run "ingress_rule_expands_to_one_described_rule_per_source" {
  command = plan
  variables {
    ingress_rules = {
      https = {
        description        = "HTTPS from the load balancer and the VPC"
        from_port          = 443
        to_port            = 443
        cidrs              = ["10.20.0.0/16"]
        security_group_ids = ["sg-0123456789abcdef0"]
        prefix_list_ids    = ["pl-0123456789abcdef0"]
      }
    }
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.this) == 3 && toset(keys(aws_vpc_security_group_ingress_rule.this)) == toset(["https/cidr/0", "https/sg/0", "https/pl/0"])
    error_message = "one rule resource per source"
  }
  assert {
    condition     = alltrue([for r in values(aws_vpc_security_group_ingress_rule.this) : r.description == "HTTPS from the load balancer and the VPC" && r.ip_protocol == "tcp" && r.from_port == 443 && r.to_port == 443])
    error_message = "description, protocol and ports on every rule"
  }
  assert {
    condition     = aws_vpc_security_group_ingress_rule.this["https/cidr/0"].cidr_ipv4 == "10.20.0.0/16" && aws_vpc_security_group_ingress_rule.this["https/sg/0"].referenced_security_group_id == "sg-0123456789abcdef0" && aws_vpc_security_group_ingress_rule.this["https/pl/0"].prefix_list_id == "pl-0123456789abcdef0"
    error_message = "each source lands in the matching argument"
  }
}

run "egress_rule_is_explicit_and_never_all_protocols" {
  command = plan
  variables {
    egress_rules = {
      database = {
        description        = "PostgreSQL to the database group"
        from_port          = 5432
        to_port            = 5432
        security_group_ids = ["sg-0fedcba9876543210"]
      }
    }
  }
  assert {
    condition     = length(aws_vpc_security_group_egress_rule.this) == 1 && aws_vpc_security_group_egress_rule.this["database/sg/0"].ip_protocol == "tcp" && aws_vpc_security_group_egress_rule.this["database/sg/0"].referenced_security_group_id == "sg-0fedcba9876543210"
    error_message = "egress is one named dependency, tcp, to a security group"
  }
}

run "rejects_ingress_from_the_whole_internet" {
  command = plan
  variables {
    ingress_rules = { web = { description = "web", from_port = 443, to_port = 443, cidrs = ["0.0.0.0/0"] } }
  }
  expect_failures = [var.ingress_rules]
}

run "rejects_very_wide_ingress_ranges" {
  command = plan
  variables {
    ingress_rules = { web = { description = "web", from_port = 443, to_port = 443, cidrs = ["10.0.0.0/7"] } }
  }
  expect_failures = [var.ingress_rules]
}

run "rejects_ipv6_ingress" {
  command = plan
  variables {
    ingress_rules = { web = { description = "web", from_port = 443, to_port = 443, cidrs = ["::/0"] } }
  }
  expect_failures = [var.ingress_rules]
}

run "rejects_a_malformed_cidr_without_crashing" {
  command = plan
  variables {
    ingress_rules = { web = { description = "web", from_port = 443, to_port = 443, cidrs = ["10.0.0.1"] } }
  }
  expect_failures = [var.ingress_rules]
}

run "rejects_ssh_and_rdp_even_inside_a_range" {
  command = plan
  variables {
    ingress_rules = { admin = { description = "range containing ssh", from_port = 20, to_port = 30, cidrs = ["10.0.0.0/16"] } }
  }
  expect_failures = [var.ingress_rules]
}

run "rejects_rdp" {
  command = plan
  variables {
    ingress_rules = { rdp = { description = "remote desktop", from_port = 3389, to_port = 3389, cidrs = ["10.0.0.0/16"] } }
  }
  expect_failures = [var.ingress_rules]
}

run "rejects_the_whole_port_range" {
  command = plan
  variables {
    ingress_rules = { all = { description = "everything", from_port = 1, to_port = 65535, cidrs = ["10.0.0.0/16"] } }
  }
  expect_failures = [var.ingress_rules]
}

run "rejects_all_protocols" {
  command = plan
  variables {
    ingress_rules = { all = { description = "all protocols", protocol = "-1", from_port = 1, to_port = 1, cidrs = ["10.0.0.0/16"] } }
  }
  expect_failures = [var.ingress_rules]
}

run "rejects_a_rule_without_a_source" {
  command = plan
  variables {
    ingress_rules = { nobody = { description = "no source", from_port = 443, to_port = 443 } }
  }
  expect_failures = [var.ingress_rules]
}

run "rejects_a_rule_without_a_description" {
  command = plan
  variables {
    ingress_rules = { web = { description = " ", from_port = 443, to_port = 443, cidrs = ["10.0.0.0/16"] } }
  }
  expect_failures = [var.ingress_rules]
}

run "rejects_open_egress" {
  command = plan
  variables {
    egress_rules = { internet = { description = "anywhere", from_port = 443, to_port = 443, cidrs = ["0.0.0.0/0"] } }
  }
  expect_failures = [var.egress_rules]
}

run "rejects_egress_on_all_protocols" {
  command = plan
  variables {
    egress_rules = { all = { description = "all", protocol = "-1", from_port = 1, to_port = 1, cidrs = ["10.0.0.0/16"] } }
  }
  expect_failures = [var.egress_rules]
}

run "rejects_bad_security_group_and_prefix_list_ids" {
  command = plan
  variables {
    ingress_rules = { web = { description = "web", from_port = 443, to_port = 443, security_group_ids = ["not-a-sg"], prefix_list_ids = ["nope"] } }
  }
  expect_failures = [var.ingress_rules]
}

run "pci_scope_accepts_private_sources" {
  command = plan
  variables {
    pci_scope     = true
    ingress_rules = { app = { description = "app tier", from_port = 8443, to_port = 8443, cidrs = ["10.20.0.0/16", "172.16.4.0/24", "192.168.1.0/24"] } }
  }
}

run "pci_scope_rejects_a_public_source_range" {
  command = plan
  variables {
    pci_scope     = true
    ingress_rules = { partner = { description = "partner range", from_port = 8443, to_port = 8443, cidrs = ["203.0.113.0/24"] } }
  }
  expect_failures = [aws_security_group.this]
}

run "non_pci_may_name_a_specific_public_partner_range" {
  command = plan
  variables {
    ingress_rules = { partner = { description = "partner range", from_port = 8443, to_port = 8443, cidrs = ["203.0.113.0/24"] } }
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.this) == 1
    error_message = "a /24 of a named partner is allowed outside the CDE"
  }
}

run "rejects_bad_identity_inputs" {
  command = plan
  variables {
    vpc_id      = "not-a-vpc"
    environment = "dev"
    owner       = "X"
    name        = "Bad Name"
    description = "x"
    cost_center = "-"
  }
  expect_failures = [var.vpc_id, var.environment, var.owner, var.name, var.description, var.cost_center]
}

run "pci_scope_boundaries_of_private_space_are_exact" {
  command = plan
  variables {
    pci_scope     = true
    ingress_rules = { edge = { description = "last private /16 of 172.16/12", from_port = 8443, to_port = 8443, cidrs = ["172.31.0.0/16"] } }
  }
}

run "pci_scope_rejects_the_range_just_above_172_16_12" {
  command = plan
  variables {
    pci_scope     = true
    ingress_rules = { edge = { description = "172.32 is public", from_port = 8443, to_port = 8443, cidrs = ["172.32.0.0/16"] } }
  }
  expect_failures = [aws_security_group.this]
}

run "pci_scope_rejects_a_public_range_that_looks_like_192_168" {
  command = plan
  variables {
    pci_scope     = true
    ingress_rules = { edge = { description = "192.169 is public", from_port = 8443, to_port = 8443, cidrs = ["192.169.0.0/24"] } }
  }
  expect_failures = [aws_security_group.this]
}

run "pci_scope_rejects_a_range_wider_than_private_space_that_starts_inside_it" {
  command = plan
  variables {
    pci_scope     = true
    ingress_rules = { wide = { description = "172.0.0.0/8 contains public space", from_port = 8443, to_port = 8443, cidrs = ["172.16.0.0/8"] } }
  }
  expect_failures = [aws_security_group.this]
}

run "rejects_an_egress_rule_that_opens_the_whole_port_range" {
  command = plan
  variables {
    egress_rules = { all = { description = "every port", from_port = 1, to_port = 65535, cidrs = ["10.0.0.0/16"] } }
  }
  expect_failures = [var.egress_rules]
}
