mock_provider "aws" {
  mock_data "aws_ssoadmin_instances" {
    defaults = {
      arns               = ["arn:aws:sso:::instance/ssoins-0123456789abcdef"]
      identity_store_ids = ["d-1234567890"]
    }
  }
  mock_resource "aws_identitystore_group" {
    defaults = { group_id = "a1b2c3d4-1111-2222-3333-444455556666" }
  }
  mock_resource "aws_ssoadmin_permission_set" {
    defaults = { arn = "arn:aws:sso:::permissionSet/ssoins-0123456789abcdef/ps-0123456789abcdef" }
  }
}

variables {
  allow_placeholder_account_ids = true
}

# The real matrix must satisfy the module's own guards, and the intent must hold: no standing admin in prod.
run "the_real_assignment_matrix_is_valid_and_gives_no_standing_admin_in_prod" {
  command = apply
  assert {
    # 4 workload x2 (ReadOnly) + 3 Developer + 3 PlatformAdmin (non-prod only) + 8x2 SecurityAudit + 1 Billing + 9 BreakGlass (8 + management)
    condition     = output.assignment_count == 8 + 3 + 3 + 16 + 1 + 9
    error_message = "unexpected assignment count"
  }
  assert {
    condition     = length([for k, a in module.access.assignments : k if a.account == "000000000001" && contains(["PlatformAdmin", "Developer"], a.permission_set)]) == 0
    error_message = "prod-core must have no PlatformAdmin/Developer assignment"
  }
  assert {
    condition     = length([for k, a in module.access.assignments : k if a.account == "000000000001" && a.permission_set == "BreakGlass"]) == 1
    error_message = "prod-core's only admin path is break-glass"
  }
}

run "placeholder_ids_block_a_real_apply" {
  command = plan
  variables {
    allow_placeholder_account_ids = false
  }
  expect_failures = [terraform_data.ids_are_real]
}

run "no_standing_admin_in_any_shared_account_either" {
  command = apply
  assert {
    condition     = length([for k, a in module.access.assignments : k if contains(["000000000005", "000000000006", "000000000007", "000000000008"], a.account) && a.permission_set == "PlatformAdmin"]) == 0
    error_message = "shared accounts hold state, audit evidence and the TGW: break-glass only"
  }
  assert {
    condition     = length([for k, a in module.access.assignments : k if a.account == "000000000000" && a.permission_set == "BreakGlass"]) == 1
    error_message = "break-glass reaches the management account (root sessions start there)"
  }
}
