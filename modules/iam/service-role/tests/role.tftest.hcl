# Real provider in plan mode with dummy credentials: nothing here calls AWS. The caller identity is overridden.
provider "aws" {
  region                      = "eu-central-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

override_data {
  target = data.aws_caller_identity.this
  values = { account_id = "111111111111" }
}

variables {
  team                     = "payments"
  service                  = "checkout"
  environment              = "sandbox"
  owner                    = "payments-team"
  name                     = "worker"
  permissions_boundary_arn = "arn:aws:iam::111111111111:policy/tf-apply-boundary"
  trusted_services         = ["ecs-tasks.amazonaws.com"]
}

run "role_is_named_pathed_and_bounded" {
  command = plan
  assert {
    condition     = aws_iam_role.this.name == "payments-checkout-worker-sandbox"
    error_message = "role name must be <team>-<service>-<name>-<env>"
  }
  assert {
    condition     = aws_iam_role.this.path == "/workload/teams/payments/"
    error_message = "the role path must be <path_root>teams/<team>/"
  }
  assert {
    condition     = aws_iam_role.this.permissions_boundary == "arn:aws:iam::111111111111:policy/tf-apply-boundary"
    error_message = "the permissions boundary must be attached to the role"
  }
}

# ---- the boundary is required: every way of omitting or faking it is refused ----
run "boundary_must_be_supplied" {
  command = plan
  variables {
    permissions_boundary_arn = null
  }
  expect_failures = [var.permissions_boundary_arn]
}

run "empty_boundary_is_refused" {
  command = plan
  variables {
    permissions_boundary_arn = ""
  }
  expect_failures = [var.permissions_boundary_arn]
}

run "malformed_boundary_is_refused" {
  command = plan
  variables {
    permissions_boundary_arn = "tf-apply-boundary"
  }
  expect_failures = [var.permissions_boundary_arn]
}

run "a_role_arn_is_not_a_boundary" {
  command = plan
  variables {
    permissions_boundary_arn = "arn:aws:iam::111111111111:role/admin"
  }
  expect_failures = [var.permissions_boundary_arn]
}

run "boundary_from_another_account_is_refused" {
  command = plan
  variables {
    permissions_boundary_arn = "arn:aws:iam::222222222222:policy/tf-apply-boundary"
  }
  expect_failures = [aws_iam_role.this]
}

# ---- trust ----
run "trust_is_service_only_and_pinned_to_the_account" {
  command = plan
  assert {
    condition     = jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Principal.Service == "ecs-tasks.amazonaws.com"
    error_message = "the trust policy must name the service principal"
  }
  assert {
    condition     = jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Condition.StringEquals["aws:SourceAccount"] == "111111111111"
    error_message = "the trust policy must be pinned to this account (confused deputy)"
  }
  assert {
    condition     = jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Action == "sts:AssumeRole"
    error_message = "a plain service role only needs sts:AssumeRole"
  }
}

run "pod_identity_adds_tag_session" {
  command = plan
  variables {
    trusted_services = ["pods.eks.amazonaws.com"]
  }
  assert {
    condition     = join(",", sort(jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Action)) == "sts:AssumeRole,sts:TagSession"
    error_message = "EKS Pod Identity needs sts:AssumeRole and sts:TagSession"
  }
}

run "account_principals_cannot_be_trusted" {
  command = plan
  variables {
    trusted_services = ["arn:aws:iam::222222222222:root"]
  }
  expect_failures = [var.trusted_services]
}

run "wildcard_principal_is_refused" {
  command = plan
  variables {
    trusted_services = ["*"]
  }
  expect_failures = [var.trusted_services]
}

run "iam_service_principal_is_refused" {
  command = plan
  variables {
    trusted_services = ["iam.amazonaws.com"]
  }
  expect_failures = [var.trusted_services]
}

run "at_least_one_service_is_required" {
  command = plan
  variables {
    trusted_services = []
  }
  expect_failures = [var.trusted_services]
}

# ---- policy statements ----
run "no_inline_policy_without_statements" {
  command = plan
  assert {
    condition     = length(aws_iam_role_policy.inline) == 0
    error_message = "no statements, no inline policy (a role with no permissions is valid)"
  }
}

run "statements_become_allow_only_policy" {
  command = plan
  variables {
    policy_statements = [{
      sid       = "ReadUploads"
      actions   = ["s3:GetObject"]
      resources = ["arn:aws:s3:::payments-checkout-uploads-sandbox-111111111111/*"]
      conditions = [{
        test     = "StringEquals"
        variable = "aws:ResourceAccount"
        values   = ["111111111111"]
      }]
    }]
  }
  assert {
    condition     = length(aws_iam_role_policy.inline) == 1
    error_message = "one inline policy expected"
  }
  assert {
    condition     = data.aws_iam_policy_document.inline[0].statement[0].effect == "Allow" && data.aws_iam_policy_document.inline[0].statement[0].sid == "ReadUploads"
    error_message = "statements must be Allow with the given sid"
  }
  assert {
    condition     = length(data.aws_iam_policy_document.inline[0].statement[0].condition) == 1
    error_message = "the condition must reach the policy"
  }
}

run "bare_star_action_is_refused" {
  command = plan
  variables {
    policy_statements = [{ sid = "All", actions = ["*"], resources = ["arn:aws:s3:::x/*"] }]
  }
  expect_failures = [var.policy_statements]
}

run "iam_actions_are_refused" {
  command = plan
  variables {
    policy_statements = [{ sid = "Escalate", actions = ["iam:PassRole"], resources = ["arn:aws:iam::111111111111:role/x"] }]
  }
  expect_failures = [var.policy_statements]
}

run "iam_wildcard_service_is_refused" {
  command = plan
  variables {
    policy_statements = [{ sid = "Escalate", actions = ["IAM:*"], resources = ["arn:aws:iam::111111111111:role/x"] }]
  }
  expect_failures = [var.policy_statements]
}

run "sts_actions_are_refused" {
  command = plan
  variables {
    policy_statements = [{ sid = "Hop", actions = ["sts:AssumeRole"], resources = ["arn:aws:iam::111111111111:role/x"] }]
  }
  expect_failures = [var.policy_statements]
}

run "kms_key_administration_is_refused" {
  command = plan
  variables {
    policy_statements = [{ sid = "Keys", actions = ["kms:PutKeyPolicy"], resources = ["arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ab"] }]
  }
  expect_failures = [var.policy_statements]
}

run "kms_wildcards_and_lowercase_are_refused" {
  command = plan
  variables {
    policy_statements = [{ sid = "Keys", actions = ["kms:*", "kms:putkeypolicy", "kms:Sch*", "kms:CreateGrant"], resources = ["arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ab"] }]
  }
  expect_failures = [var.policy_statements]
}

run "kms_use_is_allowed" {
  command = plan
  variables {
    policy_statements = [{ sid = "Keys", actions = ["kms:Decrypt", "kms:GenerateDataKey"], resources = ["arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ab"] }]
  }
  assert {
    condition     = length(aws_iam_role_policy.inline) == 1
    error_message = "using a key (decrypt, generate data key) is allowed"
  }
}

run "star_resource_is_refused" {
  command = plan
  variables {
    policy_statements = [{ sid = "All", actions = ["s3:GetObject"], resources = ["*"] }]
  }
  expect_failures = [var.policy_statements]
}

# ---- naming, tags, publication ----
run "reserved_team_name_is_refused" {
  command = plan
  variables {
    team = "platform"
  }
  expect_failures = [var.team]
}

run "role_name_length_is_checked" {
  command = plan
  variables {
    team    = "aaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    service = "aaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    name    = "worker-role"
  }
  expect_failures = [aws_iam_role.this]
}

run "path_root_shape" {
  command = plan
  variables {
    path_root = "/a/b/"
  }
  expect_failures = [var.path_root]
}

run "tags_cannot_be_overridden" {
  command = plan
  variables {
    tags = { team = "someone-else", cost-centre = "42" }
  }
  assert {
    condition     = aws_iam_role.this.tags["team"] == "payments" && aws_iam_role.this.tags["cost-centre"] == "42" && aws_iam_role.this.tags["managed-by"] == "terraform"
    error_message = "module tags win over caller tags; extra tags are kept"
  }
}

run "ssm_parameters_follow_the_convention" {
  command = plan
  assert {
    condition     = join(",", sort([for k, p in aws_ssm_parameter.this : p.name])) == "/payments/checkout/sandbox/worker/role_arn,/payments/checkout/sandbox/worker/role_name"
    error_message = "parameters must be /<team>/<service>/<env>/<name>/<attribute>"
  }
  assert {
    condition     = alltrue([for p in aws_ssm_parameter.this : p.type == "String"])
    error_message = "identifiers only: type String"
  }
}

run "ssm_publication_can_be_switched_off" {
  command = plan
  variables {
    publish_to_ssm = false
  }
  assert {
    condition     = length(aws_ssm_parameter.this) == 0
    error_message = "no parameters when publish_to_ssm = false"
  }
}
