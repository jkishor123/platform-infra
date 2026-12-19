mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_resource "aws_iam_openid_connect_provider" {
    defaults = { arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com" }
  }
  mock_resource "aws_iam_policy" {
    defaults = { arn = "arn:aws:iam::123456789012:policy/tf-apply-boundary" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/mock" }
  }
}

variables {
  github_org             = "ztask"
  github_repo            = "platform-infra"
  allow_placeholder_repo = true
  apply_environment      = "nonprod"
  state_bucket_arn       = "arn:aws:s3:::ztask-tfstate-nonprod"
  state_kms_key_arn      = "arn:aws:kms:eu-central-1:111111111111:key/11111111-1111-1111-1111-111111111111"
  state_key_prefix       = "accounts/123456789012/"
}

# ---- trust ----
run "plan_trust_is_exact_pr_and_main_only" {
  command = apply
  assert {
    condition     = jsondecode(aws_iam_role.plan.assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"] == ["repo:ztask/platform-infra:pull_request", "repo:ztask/platform-infra:ref:refs/heads/main"]
    error_message = "plan role must trust exactly PR events and main of the repo"
  }
  assert {
    condition     = jsondecode(aws_iam_role.plan.assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:aud"] == "sts.amazonaws.com"
    error_message = "audience must be sts.amazonaws.com"
  }
}

run "apply_trust_is_exact_environment" {
  command = apply
  assert {
    condition     = jsondecode(aws_iam_role.apply.assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"] == ["repo:ztask/platform-infra:environment:nonprod"]
    error_message = "apply role must trust exactly the named environment"
  }
  assert {
    condition     = !strcontains(aws_iam_role.plan.assume_role_policy, "*") && !strcontains(aws_iam_role.apply.assume_role_policy, "*") && keys(jsondecode(aws_iam_role.apply.assume_role_policy).Statement[0].Condition) == ["StringEquals"]
    error_message = "no wildcards, StringEquals only"
  }
  assert {
    condition     = aws_iam_role.plan.max_session_duration == 3600 && aws_iam_role.apply.max_session_duration == 3600
    error_message = "sessions must be <= 1 hour"
  }
}

# ---- boundary: binds tf-apply AND every role it creates ----
run "boundary_denies_roles_without_boundary" {
  command = apply
  assert {
    condition = [for s in jsondecode(aws_iam_policy.boundary[0].policy).Statement : s if s.Sid == "RolesOnlyWithBoundary"][0].Effect == "Deny" && (
      [for s in jsondecode(aws_iam_policy.boundary[0].policy).Statement : s if s.Sid == "RolesOnlyWithBoundary"][0].Condition.StringNotEquals["iam:PermissionsBoundary"] == "arn:aws:iam::123456789012:policy/tf-apply-boundary"
    )
    error_message = "creating a role without THIS boundary must be denied inside the boundary itself (so created roles cannot spawn unbounded roles)"
  }
  assert {
    condition     = [for s in jsondecode(aws_iam_policy.boundary[0].policy).Statement : s if s.Sid == "NeverRemoveBoundary"][0].Effect == "Deny"
    error_message = "removing a boundary must be denied by the boundary"
  }
}

run "boundary_blocks_users_keys_and_roles_outside_workload_path" {
  command = apply
  assert {
    condition = [for s in jsondecode(aws_iam_policy.boundary[0].policy).Statement : s if s.Sid == "NoLongLivedCredentials"][0].Effect == "Deny" && contains(
      [for s in jsondecode(aws_iam_policy.boundary[0].policy).Statement : s if s.Sid == "NoLongLivedCredentials"][0].Action, "iam:CreateAccessKey"
    )
    error_message = "no IAM users / access keys"
  }
  assert {
    condition = [for s in jsondecode(aws_iam_policy.boundary[0].policy).Statement : s if s.Sid == "RoleChangesOnlyInWorkloadPath"][0].NotResource == "arn:aws:iam::123456789012:role/workload/*" && alltrue([
      for a in ["iam:UpdateAssumeRolePolicy", "iam:AttachRolePolicy", "iam:PutRolePolicy", "iam:PassRole", "iam:CreateRole"] :
      contains([for s in jsondecode(aws_iam_policy.boundary[0].policy).Statement : s if s.Sid == "RoleChangesOnlyInWorkloadPath"][0].Action, a)
    ])
    error_message = "role changes and PassRole outside /workload/ (e.g. OrganizationAccountAccessRole, SSO roles) must be denied"
  }
}

run "apply_identity_policy_never_grants_iam_on_all_roles" {
  command = apply
  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_role_policy.apply_access.policy).Statement : s.Resource != "arn:aws:iam::123456789012:role/*" if s.Effect == "Allow"])
    error_message = "no Allow may target role/* (only role/workload/*)"
  }
  assert {
    condition = alltrue([for s in jsondecode(aws_iam_role_policy.apply_access.policy).Statement :
      try(s.Condition.StringEquals["iam:PermissionsBoundary"], "") == "arn:aws:iam::123456789012:policy/tf-apply-boundary"
      if contains(["CreateWorkloadRolesWithBoundary", "ChangeWorkloadRolePolicies"], s.Sid)
    ])
    error_message = "creating roles and changing their policies requires the boundary condition"
  }
  assert {
    condition     = aws_iam_role.apply.permissions_boundary == "arn:aws:iam::123456789012:policy/tf-apply-boundary"
    error_message = "apply role must carry the boundary"
  }
}

run "boundary_protects_ci_identity_and_audit" {
  command = apply
  assert {
    condition = alltrue([for arn in ["arn:aws:iam::123456789012:role/tf-apply", "arn:aws:iam::123456789012:role/tf-plan", "arn:aws:iam::123456789012:policy/tf-apply-boundary", "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"] :
      contains([for s in jsondecode(aws_iam_policy.boundary[0].policy).Statement : s if s.Sid == "ProtectCiIdentity"][0].Resource, arn)
    ])
    error_message = "CI roles, boundary and OIDC provider must be protected"
  }
  assert {
    condition     = contains([for s in jsondecode(aws_iam_policy.boundary[0].policy).Statement : s if s.Sid == "ProtectAuditTrail"][0].Action, "cloudtrail:StopLogging")
    error_message = "audit trail must be protected"
  }
}

run "no_state_statements_unless_requested" {
  command = apply
  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.boundary[0].policy).Statement : s if contains(["ProtectStateConfig", "NoOtherZoneState"], s.Sid)]) == 0
    error_message = "state statements only when ARNs are passed"
  }
}

# ---- tooling account: cannot tamper with state it does not own ----
run "tooling_profile_protects_state_and_other_zones" {
  command = apply
  variables {
    apply_environment        = "tooling"
    protected_state_arns     = ["arn:aws:s3:::ztask-tfstate-prod", "arn:aws:s3:::ztask-tfstate-prod/*", "arn:aws:kms:eu-central-1:111111111111:key/22222222-2222-2222-2222-222222222222"]
    denied_state_object_arns = ["arn:aws:s3:::ztask-tfstate-prod/*"]
  }
  assert {
    condition = [for s in jsondecode(aws_iam_policy.boundary[0].policy).Statement : s if s.Sid == "ProtectStateConfig"][0].Effect == "Deny" && alltrue([
      for a in ["s3:PutBucketPolicy", "s3:DeleteObjectVersion", "s3:PutReplicationConfiguration", "kms:ScheduleKeyDeletion", "kms:PutKeyPolicy"] :
      contains([for s in jsondecode(aws_iam_policy.boundary[0].policy).Statement : s if s.Sid == "ProtectStateConfig"][0].Action, a)
    ])
    error_message = "state config tampering must be denied for the tooling pipeline"
  }
  assert {
    condition     = [for s in jsondecode(aws_iam_policy.boundary[0].policy).Statement : s if s.Sid == "NoOtherZoneState"][0].Resource == ["arn:aws:s3:::ztask-tfstate-prod/*"]
    error_message = "other zones' objects must be unreadable"
  }
  assert {
    condition     = jsondecode(aws_iam_role.apply.assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"] == ["repo:ztask/platform-infra:environment:tooling"]
    error_message = "tooling has its own GitHub environment"
  }
}

run "tooling_without_protected_state_is_rejected" {
  command = plan
  variables {
    apply_environment = "tooling"
  }
  expect_failures = [check.tooling_protects_state]
}

# ---- plan role: read-only, no customer data, own state prefix only ----
run "plan_role_cannot_read_data_or_other_state" {
  command = apply
  assert {
    condition     = [for s in jsondecode(aws_iam_role_policy.plan_deny_data.policy).Statement : s if s.Sid == "NoObjectReadsExceptOwnState"][0].NotResource == "arn:aws:s3:::ztask-tfstate-nonprod/accounts/123456789012/*" && [for s in jsondecode(aws_iam_role_policy.plan_deny_data.policy).Statement : s if s.Sid == "NoObjectReadsExceptOwnState"][0].Effect == "Deny"
    error_message = "S3 object reads must be denied everywhere except the own state prefix"
  }
  assert {
    condition = alltrue([for a in ["dynamodb:Scan", "sqs:ReceiveMessage", "kinesis:GetRecords"] :
      contains([for s in jsondecode(aws_iam_role_policy.plan_deny_data.policy).Statement : s if s.Sid == "NoDataPlaneReads"][0].Action, a)
    ]) && contains([for s in jsondecode(aws_iam_role_policy.plan_deny_data.policy).Statement : s if s.Sid == "NoSecretReads"][0].Action, "secretsmanager:GetSecretValue")
    error_message = "data-plane and secret reads must be denied"
  }
  assert {
    condition     = !strcontains(aws_iam_role_policy.plan_state.policy, "s3:PutObject") && strcontains(aws_iam_role_policy.plan_state.policy, "accounts/123456789012/")
    error_message = "plan role: read-only state, own prefix"
  }
}

# ---- management account ----
run "org_apply_cannot_close_leave_or_touch_iam" {
  command = apply
  variables {
    apply_environment = "org"
  }
  assert {
    condition = alltrue([for a in ["organizations:CloseAccount", "organizations:LeaveOrganization", "organizations:DeleteOrganization", "organizations:RemoveAccountFromOrganization"] :
      contains([for s in jsondecode(aws_iam_role_policy.apply_access.policy).Statement : s if s.Sid == "NoIrreversibleOrgActions"][0].Action, a)
    ]) && [for s in jsondecode(aws_iam_role_policy.apply_access.policy).Statement : s if s.Sid == "NoIrreversibleOrgActions"][0].Effect == "Deny"
    error_message = "org role must explicitly deny the irreversible actions"
  }
  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_role_policy.apply_access.policy).Statement : alltrue([for a in(try(tolist(s.Action), [s.Action])) : startswith(a, "organizations:") || startswith(a, "budgets:") || startswith(a, "ce:") || contains(["iam:CreateServiceLinkedRole", "sts:GetCallerIdentity"], a) || can(regex("^(guardduty|securityhub):(Enable|Disable|List)OrganizationAdminAccount", a)) || a == "guardduty:ListOrganizationAdminAccounts" || a == "securityhub:ListOrganizationAdminAccounts"]) if s.Effect == "Allow"])
    error_message = "org role: Organizations, delegated-admin designation and FinOps (budgets/ce) only, nothing else"
  }
  assert {
    condition     = contains([for s in jsondecode(aws_iam_role_policy.apply_access.policy).Statement : s.Sid], "FinOps") && !anytrue([for s in jsondecode(aws_iam_role_policy.apply_access.policy).Statement : contains(try(tolist(s.Action), [s.Action]), "ce:*") || contains(try(tolist(s.Action), [s.Action]), "*")])
    error_message = "org apply can manage budgets and anomaly/cost-tag resources, but not all of Cost Explorer"
  }
  assert {
    condition     = length(aws_iam_role_policy_attachment.apply_poweruser) == 0 && length(aws_iam_policy.boundary) == 0 && aws_iam_role.apply.permissions_boundary == null
    error_message = "org role: no PowerUserAccess, no boundary"
  }
}

# ---- input validation ----
run "rejects_wildcard_org" {
  command = plan
  variables {
    github_org = "zt*"
  }
  expect_failures = [var.github_org]
}

run "rejects_wildcard_repo" {
  command = plan
  variables {
    github_repo = "*"
  }
  expect_failures = [var.github_repo]
}

run "rejects_unknown_environment" {
  command = plan
  variables {
    apply_environment = "dev"
  }
  expect_failures = [var.apply_environment]
}

run "rejects_wildcard_state_prefix" {
  command = plan
  variables {
    state_key_prefix = "accounts/*/"
  }
  expect_failures = [var.state_key_prefix]
}

run "rejects_placeholder_repo_without_flag" {
  command = plan
  variables {
    allow_placeholder_repo = false
  }
  expect_failures = [var.github_repo]
}

run "rejects_bad_workload_path" {
  command = plan
  variables {
    workload_role_path = "/"
  }
  expect_failures = [var.workload_role_path]
}
