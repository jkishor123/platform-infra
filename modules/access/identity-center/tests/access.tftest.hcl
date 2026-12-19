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
  prod_account_ids = ["111111111111"]
  groups = {
    "platform-admins" = "Platform engineers"
    "developers"      = "Application developers"
    "break-glass"     = "Emergency access, no standing members"
  }
  permission_sets = {
    ReadOnly = {
      description         = "Read-only"
      session_duration    = "PT4H"
      managed_policy_arns = ["arn:aws:iam::aws:policy/ReadOnlyAccess"]
      inline_policy       = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Deny\",\"Action\":\"secretsmanager:GetSecretValue\",\"Resource\":\"*\"}]}"
    }
    PlatformAdmin = {
      description         = "Admin"
      session_duration    = "PT1H"
      managed_policy_arns = ["arn:aws:iam::aws:policy/AdministratorAccess"]
      admin               = true
    }
    BreakGlass = {
      description         = "Emergency admin"
      session_duration    = "PT1H"
      managed_policy_arns = ["arn:aws:iam::aws:policy/AdministratorAccess"]
      admin               = true
    }
  }
  assignments = [
    { group = "developers", permission_set = "ReadOnly", accounts = ["111111111111", "222222222222"] },
    { group = "platform-admins", permission_set = "PlatformAdmin", accounts = ["222222222222"] },
    { group = "break-glass", permission_set = "BreakGlass", accounts = ["111111111111", "222222222222"] },
  ]
}

run "groups_permission_sets_and_one_assignment_per_account" {
  command = apply
  assert {
    condition     = length(aws_identitystore_group.this) == 3 && length(aws_ssoadmin_permission_set.this) == 3
    error_message = "3 groups, 3 permission sets"
  }
  assert {
    condition     = length(aws_ssoadmin_account_assignment.this) == 5 && alltrue([for a in aws_ssoadmin_account_assignment.this : a.principal_type == "GROUP" && a.target_type == "AWS_ACCOUNT"])
    error_message = "5 group assignments (2 + 1 + 2), never to individual users"
  }
}

run "the_break_glass_set_keeps_the_exact_name_the_scps_exempt" {
  command = apply
  assert {
    condition     = aws_ssoadmin_permission_set.this["BreakGlass"].name == "BreakGlass" && aws_ssoadmin_permission_set.this["BreakGlass"].session_duration == "PT1H"
    error_message = "SCPs exempt AWSReservedSSO_BreakGlass_*: renaming the set would lock break-glass out or void the exemption"
  }
}

run "managed_and_inline_policies_are_attached_where_declared" {
  command = apply
  assert {
    condition     = length(aws_ssoadmin_managed_policy_attachment.this) == 3 && length(aws_ssoadmin_permission_set_inline_policy.this) == 1 && contains(keys(aws_ssoadmin_permission_set_inline_policy.this), "ReadOnly")
    error_message = "3 managed attachments, one inline policy (ReadOnly's deny)"
  }
}

run "admin_for_a_prod_account_through_a_normal_group_is_rejected" {
  command = plan
  variables {
    assignments = [{ group = "platform-admins", permission_set = "PlatformAdmin", accounts = ["111111111111"] }]
  }
  expect_failures = [var.assignments]
}

run "a_non_admin_but_powerful_set_is_also_kept_out_of_prod" {
  command = plan
  variables {
    permission_sets = {
      Developer = { description = "x", session_duration = "PT8H", managed_policy_arns = ["arn:aws:iam::aws:policy/PowerUserAccess"] }
    }
    assignments = [{ group = "developers", permission_set = "Developer", accounts = ["111111111111"] }]
  }
  expect_failures = [var.assignments]
}

run "an_empty_prod_account_list_is_rejected_so_the_guard_cannot_silently_turn_off" {
  command = plan
  variables {
    prod_account_ids = []
  }
  expect_failures = [var.prod_account_ids]
}

run "break_glass_may_hold_admin_in_prod" {
  command = plan
  variables {
    assignments = [{ group = "break-glass", permission_set = "BreakGlass", accounts = ["111111111111"] }]
  }
}

run "a_break_glass_style_group_list_can_be_extended_deliberately" {
  command = plan
  variables {
    prod_admin_groups = ["break-glass", "platform-admins"]
    assignments       = [{ group = "platform-admins", permission_set = "PlatformAdmin", accounts = ["111111111111"] }]
  }
}

run "rejects_unknown_group" {
  command = plan
  variables {
    assignments = [{ group = "ghosts", permission_set = "ReadOnly", accounts = ["222222222222"] }]
  }
  expect_failures = [var.assignments]
}

run "rejects_unknown_permission_set" {
  command = plan
  variables {
    assignments = [{ group = "developers", permission_set = "Nope", accounts = ["222222222222"] }]
  }
  expect_failures = [var.assignments]
}

run "rejects_bad_account_ids_and_empty_assignments" {
  command = plan
  variables {
    assignments = [{ group = "developers", permission_set = "ReadOnly", accounts = ["12345"] }]
  }
  expect_failures = [var.assignments]
}

run "rejects_sub_hour_sessions" {
  command = plan
  variables {
    permission_sets = {
      X = { description = "x", session_duration = "PT30M", managed_policy_arns = ["arn:aws:iam::aws:policy/ReadOnlyAccess"] }
    }
    assignments = []
  }
  expect_failures = [var.permission_sets]
}

run "rejects_long_admin_sessions" {
  command = plan
  variables {
    permission_sets = {
      Admin = { description = "x", session_duration = "PT8H", managed_policy_arns = ["arn:aws:iam::aws:policy/AdministratorAccess"], admin = true }
    }
    assignments = []
  }
  expect_failures = [var.permission_sets]
}

run "rejects_customer_managed_or_garbage_policy_arns" {
  command = plan
  variables {
    permission_sets = {
      X = { description = "x", session_duration = "PT4H", managed_policy_arns = ["arn:aws:iam::123456789012:policy/mine"] }
    }
    assignments = []
  }
  expect_failures = [var.permission_sets]
}

run "rejects_a_permission_set_that_grants_nothing" {
  command = plan
  variables {
    permission_sets = {
      X = { description = "x", session_duration = "PT4H", managed_policy_arns = [] }
    }
    assignments = []
  }
  expect_failures = [var.permission_sets]
}
