mock_provider "aws" {}

variables {
  name        = "staging-core"
  email       = "aws+staging-core@ztask.com"
  environment = "staging"
  env_to_ou_id = {
    prod    = "ou-ab12-prod0001"
    staging = "ou-ab12-nonp0001"
    test    = "ou-ab12-nonp0001"
    shared  = "r-ab12"
  }
  owner       = "platform"
  cost_center = "cc-100"
}

run "places_account_in_env_ou" {
  command = plan
  assert {
    condition     = aws_organizations_account.this.parent_id == "ou-ab12-nonp0001"
    error_message = "staging must land in the non-prod OU"
  }
  assert {
    condition     = aws_organizations_account.this.close_on_deletion == false
    error_message = "close_on_deletion must be false"
  }
  assert {
    condition     = aws_organizations_account.this.tags["pci-scope"] == "false" && aws_organizations_account.this.tags["owner"] == "platform"
    error_message = "mandatory tags missing"
  }
}

run "prod_goes_to_prod_ou_with_pci_tag" {
  command = plan
  variables {
    name        = "prod-cde"
    email       = "aws+prod-cde@ztask.com"
    environment = "prod"
    pci_scope   = true
  }
  assert {
    condition     = aws_organizations_account.this.parent_id == "ou-ab12-prod0001" && aws_organizations_account.this.tags["pci-scope"] == "true"
    error_message = "prod must land in prod OU and carry pci-scope=true"
  }
}

run "shared_goes_to_root" {
  command = plan
  variables {
    name        = "shared-tooling"
    email       = "aws+shared-tooling@ztask.com"
    environment = "shared"
  }
  assert {
    condition     = aws_organizations_account.this.parent_id == "r-ab12"
    error_message = "shared must land in the org root"
  }
}

run "unknown_environment_fails_closed" {
  command = plan
  variables {
    environment = "prd"
  }
  expect_failures = [var.environment]
}

run "rejects_bad_email" {
  command = plan
  variables {
    email = "not-an-email"
  }
  expect_failures = [var.email]
}

run "rejects_bad_name" {
  command = plan
  variables {
    name = "Prod Core!"
  }
  expect_failures = [var.name]
}

run "rejects_empty_owner" {
  command = plan
  variables {
    owner = "  "
  }
  expect_failures = [var.owner]
}

run "rejects_empty_cost_center" {
  command = plan
  variables {
    cost_center = ""
  }
  expect_failures = [var.cost_center]
}
