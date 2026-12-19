mock_provider "aws" {}

variables {
  root_id = "r-ab12"
  environments = {
    prod    = "prod"
    staging = "non-prod"
    sandbox = "non-prod"
    test    = "non-prod"
  }
}

run "creates_exactly_two_ous" {
  command = apply
  assert {
    condition     = length(aws_organizations_organizational_unit.this) == 2
    error_message = "expected exactly 2 OUs"
  }
  assert {
    condition     = toset(keys(aws_organizations_organizational_unit.this)) == toset(["prod", "non-prod"])
    error_message = "OUs must be prod and non-prod"
  }
}

run "env_mapping_is_correct" {
  command = apply
  assert {
    condition     = output.env_to_ou_id["staging"] == output.ou_ids["non-prod"] && output.env_to_ou_id["test"] == output.ou_ids["non-prod"]
    error_message = "non-prod envs must map to the non-prod OU"
  }
  assert {
    condition     = output.env_to_ou_id["prod"] == output.ou_ids["prod"]
    error_message = "prod must map to the prod OU"
  }
  assert {
    condition     = output.env_to_ou_id["shared"] == "r-ab12"
    error_message = "shared must map to the root"
  }
}

run "shared_can_be_disabled" {
  command = apply
  variables {
    shared_at_root = false
  }
  assert {
    condition     = !contains(keys(output.env_to_ou_id), "shared")
    error_message = "shared must be absent when shared_at_root=false"
  }
}

run "rejects_third_ou" {
  command = plan
  variables {
    environments = { prod = "prod", pci = "pci" }
  }
  expect_failures = [var.environments]
}

run "rejects_reserved_shared_env" {
  command = plan
  variables {
    environments = { shared = "prod" }
  }
  expect_failures = [var.environments]
}

run "rejects_only_one_ou_in_use" {
  command = plan
  variables {
    environments = { staging = "non-prod", test = "non-prod" }
  }
  expect_failures = [var.environments]
}
