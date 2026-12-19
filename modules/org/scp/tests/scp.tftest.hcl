mock_provider "aws" {}

variables {
  policies = {
    a = { description = "a", content = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Deny\",\"Action\":\"organizations:LeaveOrganization\",\"Resource\":\"*\"}]}", targets = { root = "r-ab12" } }
    b = { description = "b", content = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Deny\",\"Action\":\"iam:CreateUser\",\"Resource\":\"*\"}]}", targets = { prod = "ou-ab12-prod0001", acct = "123456789012" } }
  }
}

run "creates_policies_and_one_attachment_per_target" {
  command = apply
  assert {
    condition     = length(aws_organizations_policy.this) == 2 && length(aws_organizations_policy_attachment.this) == 3
    error_message = "expected 2 policies and 3 attachments"
  }
  assert {
    condition     = alltrue([for p in aws_organizations_policy.this : p.type == "SERVICE_CONTROL_POLICY"])
    error_message = "type must be SERVICE_CONTROL_POLICY"
  }
}

run "policy_without_targets_is_created_but_not_attached" {
  command = apply
  variables {
    policies = {
      a = { description = "a", content = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Deny\",\"Action\":\"iam:CreateUser\",\"Resource\":\"*\"}]}", targets = {} }
    }
  }
  assert {
    condition     = length(aws_organizations_policy.this) == 1 && length(aws_organizations_policy_attachment.this) == 0
    error_message = "stage 'off' must create but not attach"
  }
}

run "rejects_allow_statements" {
  command = plan
  variables {
    policies = {
      a = { description = "a", content = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"*\",\"Resource\":\"*\"}]}", targets = { root = "r-ab12" } }
    }
  }
  expect_failures = [var.policies]
}

run "rejects_oversized_policy" {
  command = plan
  variables {
    policies = {
      a = { description = "a", content = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Deny\",\"Action\":\"iam:CreateUser\",\"Resource\":\"*\",\"Sid\":\"${join("", [for i in range(600) : "xxxxxxxxxx"])}\"}]}", targets = { root = "r-ab12" } }
    }
  }
  expect_failures = [var.policies]
}

run "rejects_more_than_four_custom_scps_on_one_target" {
  command = plan
  variables {
    policies = { for n in ["p1", "p2", "p3", "p4", "p5"] : n => {
      description = n
      content     = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Deny\",\"Action\":\"iam:CreateUser\",\"Resource\":\"*\"}]}"
      targets     = { root = "r-ab12" }
    } }
  }
  expect_failures = [var.policies]
}

run "rejects_bad_target_id" {
  command = plan
  variables {
    policies = {
      a = { description = "a", content = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Deny\",\"Action\":\"iam:CreateUser\",\"Resource\":\"*\"}]}", targets = { x = "not-an-id" } }
    }
  }
  expect_failures = [var.policies]
}
