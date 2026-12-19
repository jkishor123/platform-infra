data "aws_caller_identity" "current" {}

locals {
  account_id        = data.aws_caller_identity.current.account_id
  is_org            = var.apply_environment == "org"
  oidc_host         = "token.actions.githubusercontent.com"
  repo_ref          = "${var.github_org}/${var.github_repo}"
  provider_arn      = var.create_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : var.existing_oidc_provider_arn
  plan_role         = "tf-plan"
  apply_role        = "tf-apply"
  boundary_arn      = "arn:aws:iam::${local.account_id}:policy/tf-apply-boundary"
  workload_role_arn = "arn:aws:iam::${local.account_id}:role${var.workload_role_path}*"
  protected_arn = [
    "arn:aws:iam::${local.account_id}:role/${local.plan_role}",
    "arn:aws:iam::${local.account_id}:role/${local.apply_role}",
    "arn:aws:iam::${local.account_id}:policy/tf-apply-boundary",
    "arn:aws:iam::${local.account_id}:oidc-provider/${local.oidc_host}",
  ]

  # Exact-match trust (StringEquals, no wildcards). plan: PR events, plus main-branch runs (merge-time plan, nightly drift).
  # apply: only the named GitHub Environment, which itself is restricted to main + reviewers in GitHub.
  trust = { for k, sub in {
    plan = [
      "repo:${local.repo_ref}:pull_request",
      "repo:${local.repo_ref}:ref:refs/heads/main",
    ]
    apply = ["repo:${local.repo_ref}:environment:${var.apply_environment}"]
    } : k => jsonencode({
      Version = "2012-10-17"
      Statement = [{
        Effect    = "Allow"
        Principal = { Federated = local.provider_arn }
        Action    = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "${local.oidc_host}:aud" = "sts.amazonaws.com"
            "${local.oidc_host}:sub" = sub
          }
        }
      }]
    })
  }

  state_read_write = {
    plan  = ["s3:GetObject"]
    apply = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
  }
  kms_actions = {
    plan  = ["kms:Decrypt", "kms:DescribeKey"]
    apply = ["kms:Decrypt", "kms:Encrypt", "kms:GenerateDataKey", "kms:DescribeKey"]
  }
  state_policy = { for k in ["plan", "apply"] : k => jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "StateObjects", Effect = "Allow", Action = local.state_read_write[k], Resource = "${var.state_bucket_arn}/${var.state_key_prefix}*" },
      { Sid = "StateList", Effect = "Allow", Action = "s3:ListBucket", Resource = var.state_bucket_arn,
      Condition = { StringLike = { "s3:prefix" = "${var.state_key_prefix}*" } } },
      { Sid = "StateKey", Effect = "Allow", Action = local.kms_actions[k], Resource = var.state_kms_key_arn },
    ]
  }) }

  plan_deny_data = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "NoSecretReads", Effect = "Deny", Resource = "*",
      Action = ["secretsmanager:GetSecretValue", "ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"] },
      # ReadOnlyAccess would let any PR (which can edit its own workflow) read customer data in every account (PCI!).
      { Sid = "NoDataPlaneReads", Effect = "Deny", Resource = "*",
      Action = ["dynamodb:GetItem", "dynamodb:BatchGetItem", "dynamodb:Query", "dynamodb:Scan", "sqs:ReceiveMessage", "kinesis:GetRecords"] },
      # Object reads are denied everywhere EXCEPT this account's own state prefix (NotResource = deny all other resources).
      { Sid = "NoObjectReadsExceptOwnState", Effect = "Deny", Action = ["s3:GetObject", "s3:GetObjectVersion"],
      NotResource = "${var.state_bucket_arn}/${var.state_key_prefix}*" },
    ]
  })

  # The boundary binds tf-apply AND every role it creates (creation without the boundary is denied), so a created
  # role cannot be used to escape: no unbounded roles, no users/keys, no role changes outside the workload path.
  boundary = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      { Sid = "AllowAll", Effect = "Allow", Action = "*", Resource = "*" },
      { Sid = "ProtectCiIdentity", Effect = "Deny", Resource = local.protected_arn,
      Action = ["iam:Delete*", "iam:Update*", "iam:Put*", "iam:Attach*", "iam:Detach*", "iam:CreatePolicyVersion", "iam:SetDefaultPolicyVersion", "iam:Tag*", "iam:Untag*", "iam:AddClientIDToOpenIDConnectProvider", "iam:RemoveClientIDFromOpenIDConnectProvider"] },
      { Sid = "ProtectAuditTrail", Effect = "Deny", Resource = "*",
      Action = ["cloudtrail:StopLogging", "cloudtrail:DeleteTrail", "config:StopConfigurationRecorder", "config:DeleteConfigurationRecorder"] },
      { Sid = "NoOrgEscape", Effect = "Deny", Resource = "*", Action = ["organizations:LeaveOrganization", "organizations:CloseAccount"] },
      { Sid = "NoLongLivedCredentials", Effect = "Deny", Resource = "*",
      Action = ["iam:CreateUser", "iam:CreateAccessKey", "iam:CreateLoginProfile", "iam:UpdateLoginProfile"] },
      { Sid = "RolesOnlyWithBoundary", Effect = "Deny", Resource = "*", Action = ["iam:CreateRole", "iam:PutRolePermissionsBoundary"],
      Condition = { StringNotEquals = { "iam:PermissionsBoundary" = local.boundary_arn } } },
      { Sid = "NeverRemoveBoundary", Effect = "Deny", Action = "iam:DeleteRolePermissionsBoundary", Resource = "*" },
      { Sid = "RoleChangesOnlyInWorkloadPath", Effect = "Deny", NotResource = local.workload_role_arn,
      Action = ["iam:CreateRole", "iam:DeleteRole", "iam:UpdateRole", "iam:UpdateAssumeRolePolicy", "iam:AttachRolePolicy", "iam:DetachRolePolicy", "iam:PutRolePolicy", "iam:DeleteRolePolicy", "iam:TagRole", "iam:UntagRole", "iam:PassRole", "iam:PutRolePermissionsBoundary"] },
      ],
      length(var.protected_state_arns) > 0 ? [
        { Sid = "ProtectStateConfig", Effect = "Deny", Resource = var.protected_state_arns,
          Action = ["s3:DeleteBucket", "s3:DeleteBucketPolicy", "s3:PutBucketPolicy", "s3:PutBucketVersioning", "s3:PutReplicationConfiguration", "s3:PutLifecycleConfiguration", "s3:PutEncryptionConfiguration", "s3:PutBucketPublicAccessBlock", "s3:DeleteObjectVersion",
        "kms:ScheduleKeyDeletion", "kms:DisableKey", "kms:PutKeyPolicy", "kms:DisableKeyRotation"] },
      ] : [],
      length(var.denied_state_object_arns) > 0 ? [
        { Sid = "NoOtherZoneState", Effect = "Deny", Resource = var.denied_state_object_arns,
        Action = ["s3:GetObject", "s3:GetObjectVersion", "s3:PutObject", "s3:DeleteObject"] },
      ] : [],
    )
  })

  # Identity policy of tf-apply (workload profile): IAM only for boundary-carrying roles under the workload path.
  apply_workload = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid      = "CreateWorkloadRolesWithBoundary", Effect = "Allow", Action = ["iam:CreateRole", "iam:PutRolePermissionsBoundary"],
        Resource = local.workload_role_arn,
      Condition = { StringEquals = { "iam:PermissionsBoundary" = local.boundary_arn } } },
      { Sid      = "ChangeWorkloadRolePolicies", Effect = "Allow", Action = ["iam:AttachRolePolicy", "iam:DetachRolePolicy", "iam:PutRolePolicy", "iam:DeleteRolePolicy"],
        Resource = local.workload_role_arn,
      Condition = { StringEquals = { "iam:PermissionsBoundary" = local.boundary_arn } } },
      { Sid = "ManageWorkloadRoles", Effect = "Allow", Action = ["iam:UpdateRole", "iam:UpdateAssumeRolePolicy", "iam:DeleteRole", "iam:TagRole", "iam:UntagRole", "iam:PassRole"],
      Resource = local.workload_role_arn },
      { Sid = "ReadIam", Effect = "Allow", Action = ["iam:Get*", "iam:List*"], Resource = "*" },
      { Sid    = "ManagePoliciesAndProfiles", Effect = "Allow",
        Action = ["iam:CreatePolicy", "iam:DeletePolicy", "iam:CreatePolicyVersion", "iam:DeletePolicyVersion", "iam:SetDefaultPolicyVersion", "iam:TagPolicy", "iam:UntagPolicy", "iam:CreateInstanceProfile", "iam:DeleteInstanceProfile", "iam:AddRoleToInstanceProfile", "iam:RemoveRoleFromInstanceProfile"],
      Resource = ["arn:aws:iam::${local.account_id}:policy/*", "arn:aws:iam::${local.account_id}:instance-profile/*"] },
      { Sid = "ServiceLinkedRoles", Effect = "Allow", Action = "iam:CreateServiceLinkedRole", Resource = "arn:aws:iam::${local.account_id}:role/aws-service-role/*" },
    ]
  })

  # Management account: Organizations only, and never the irreversible account/org actions.
  apply_org = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "Organizations", Effect = "Allow", Action = ["organizations:*", "iam:CreateServiceLinkedRole", "sts:GetCallerIdentity"], Resource = "*" },
      # Designating the security account as admin of GuardDuty / Security Hub is done through their own APIs.
      { Sid = "DelegatedAdminSetup", Effect = "Allow", Resource = "*",
      Action = ["guardduty:EnableOrganizationAdminAccount", "guardduty:DisableOrganizationAdminAccount", "guardduty:ListOrganizationAdminAccounts", "securityhub:EnableOrganizationAdminAccount", "securityhub:DisableOrganizationAdminAccount", "securityhub:ListOrganizationAdminAccounts"] },
      # Phase 3d FinOps lives in the management account: budgets, the anomaly monitor and cost-allocation tags.
      { Sid = "FinOps", Effect = "Allow", Resource = "*",
      Action = ["budgets:*", "ce:*Anomaly*", "ce:*CostAllocationTag*", "ce:TagResource", "ce:UntagResource", "ce:ListTagsForResource"] },
      { Sid = "NoIrreversibleOrgActions", Effect = "Deny", Resource = "*",
      Action = ["organizations:CloseAccount", "organizations:LeaveOrganization", "organizations:DeleteOrganization", "organizations:RemoveAccountFromOrganization"] },
    ]
  })
}

resource "aws_iam_openid_connect_provider" "github" {
  count          = var.create_oidc_provider ? 1 : 0
  url            = "https://${local.oidc_host}"
  client_id_list = ["sts.amazonaws.com"]
  tags           = var.tags
}

resource "aws_iam_policy" "boundary" {
  #checkov:skip=CKV_AWS_286: permissions boundary - AllowAll only sets the ceiling; effective access = intersection with the role policy, tamper paths are explicitly denied
  #checkov:skip=CKV_AWS_287: permissions boundary - AllowAll only sets the ceiling; effective access = intersection with the role policy, tamper paths are explicitly denied
  #checkov:skip=CKV_AWS_288: permissions boundary - AllowAll only sets the ceiling; effective access = intersection with the role policy, tamper paths are explicitly denied
  #checkov:skip=CKV_AWS_289: permissions boundary - AllowAll only sets the ceiling; effective access = intersection with the role policy, tamper paths are explicitly denied
  #checkov:skip=CKV_AWS_290: permissions boundary - AllowAll only sets the ceiling; effective access = intersection with the role policy, tamper paths are explicitly denied
  #checkov:skip=CKV_AWS_355: permissions boundary - AllowAll only sets the ceiling; effective access = intersection with the role policy, tamper paths are explicitly denied
  #checkov:skip=CKV_AWS_62: permissions boundary - AllowAll only sets the ceiling; effective access = intersection with the role policy, tamper paths are explicitly denied
  #checkov:skip=CKV_AWS_63: permissions boundary - AllowAll only sets the ceiling; effective access = intersection with the role policy, tamper paths are explicitly denied
  #checkov:skip=CKV2_AWS_40: permissions boundary - AllowAll only sets the ceiling; effective access = intersection with the role policy, tamper paths are explicitly denied
  count  = local.is_org ? 0 : 1
  name   = "tf-apply-boundary"
  policy = local.boundary
  tags   = var.tags
}

resource "aws_iam_role" "plan" {
  name                 = local.plan_role
  description          = "Read-only Terraform plan for PRs of ${local.repo_ref}"
  assume_role_policy   = local.trust["plan"]
  max_session_duration = 3600
  tags                 = var.tags
}

resource "aws_iam_role_policy_attachment" "plan_readonly" {
  role       = aws_iam_role.plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

resource "aws_iam_role_policy" "plan_state" {
  name   = "state-read"
  role   = aws_iam_role.plan.id
  policy = local.state_policy["plan"]
}

resource "aws_iam_role_policy" "plan_deny_data" {
  name   = "deny-data-reads"
  role   = aws_iam_role.plan.id
  policy = local.plan_deny_data
}

resource "aws_iam_role" "apply" {
  name                 = local.apply_role
  description          = "Terraform apply for GitHub Environment ${var.apply_environment} of ${local.repo_ref}"
  assume_role_policy   = local.trust["apply"]
  max_session_duration = 3600
  permissions_boundary = local.is_org ? null : aws_iam_policy.boundary[0].arn
  tags                 = var.tags
}

resource "aws_iam_role_policy_attachment" "apply_poweruser" {
  count      = local.is_org ? 0 : 1
  role       = aws_iam_role.apply.name
  policy_arn = "arn:aws:iam::aws:policy/PowerUserAccess"
}

resource "aws_iam_role_policy" "apply_access" {
  name   = local.is_org ? "organizations-only" : "iam-with-boundary"
  role   = aws_iam_role.apply.id
  policy = local.is_org ? local.apply_org : local.apply_workload
}

resource "aws_iam_role_policy" "apply_state" {
  name   = "state-rw"
  role   = aws_iam_role.apply.id
  policy = local.state_policy["apply"]
}
