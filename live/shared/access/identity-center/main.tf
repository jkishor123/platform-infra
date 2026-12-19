locals {
  ids      = jsondecode(file("${path.module}/../../../../access-accounts.json"))
  prod     = values(local.ids.prod)
  nonprod  = values(local.ids["non-prod"])
  shared   = values(local.ids.shared)
  workload = concat(local.prod, local.nonprod)
  all      = concat(local.workload, local.shared)

  deny_data_reads = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "NoSecretOrObjectReads"
      Effect = "Deny"
      Action = [
        "secretsmanager:GetSecretValue", "ssm:GetParameter*", "kms:Decrypt",
        "s3:GetObject", "s3:GetObjectVersion", "s3:GetObjectAttributes", "s3:GetObjectTagging", "s3:SelectObjectContent",
        "dynamodb:GetItem", "dynamodb:BatchGetItem", "dynamodb:Query", "dynamodb:Scan", "dynamodb:PartiQLSelect",
        "kinesis:GetRecords", "sqs:ReceiveMessage",
        "logs:GetLogEvents", "logs:FilterLogEvents", "logs:StartQuery", "logs:GetQueryResults",
        "lambda:GetFunction", "lambda:GetFunctionConfiguration"
      ]
      Resource = "*"
    }]
  })

  developer_guard = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "NoLongLivedKeysOrUsers"
        Effect   = "Deny"
        Action   = ["iam:CreateUser", "iam:CreateAccessKey", "iam:CreateLoginProfile", "iam:AttachUserPolicy", "iam:PutUserPolicy"]
        Resource = "*"
      },
      {
        Sid      = "NoAccountOrOrgChanges"
        Effect   = "Deny"
        Action   = ["organizations:*", "account:*", "sso:*", "sso-admin:*", "identitystore:*", "iam:CreateSAMLProvider", "iam:UpdateSAMLProvider", "iam:DeleteSAMLProvider", "iam:CreateOpenIDConnectProvider", "iam:UpdateOpenIDConnectProviderThumbprint", "iam:DeleteOpenIDConnectProvider"]
        Resource = "*"
      },
      {
        Sid      = "NoTamperingWithAuditServices"
        Effect   = "Deny"
        Action   = ["cloudtrail:StopLogging", "cloudtrail:DeleteTrail", "cloudtrail:UpdateTrail", "cloudtrail:PutEventSelectors", "config:StopConfigurationRecorder", "config:DeleteConfigurationRecorder", "config:DeleteDeliveryChannel", "guardduty:DeleteDetector", "guardduty:DisassociateFromMasterAccount", "securityhub:DisableSecurityHub", "access-analyzer:DeleteAnalyzer"]
        Resource = "*"
      }
    ]
  })
}

# Applying with the committed placeholder ids would create groups and permission sets and then fail on the assignments (half-applied state).
resource "terraform_data" "ids_are_real" {
  lifecycle {
    precondition {
      condition     = var.allow_placeholder_account_ids || !anytrue([for id in concat(local.all, [local.ids.management]) : can(regex("^0{11}[0-9]$", id))])
      error_message = "access-accounts.json still contains placeholder account ids (000000000NNN). Replace them with the real ids in a reviewed PR before applying."
    }
    precondition {
      condition     = length(distinct(concat(local.all, [local.ids.management]))) == length(concat(local.all, [local.ids.management]))
      error_message = "an account id appears twice in access-accounts.json (prod, non-prod and shared lists must be disjoint)."
    }
    precondition {
      condition     = length(local.prod) > 0
      error_message = "access-accounts.json has no prod accounts: the prod guard would be off."
    }
  }
}

module "access" {
  source           = "../../../../modules/access/identity-center"
  prod_account_ids = concat(local.prod, local.shared) # shared accounts are guarded like prod

  depends_on = [terraform_data.ids_are_real]

  groups = {
    "platform-admins" = "Platform engineers: administrator in non-prod and shared accounts"
    "developers"      = "Application developers: build in non-prod, read in prod"
    "security"        = "Security engineers: audit access everywhere"
    "finance"         = "Finance: billing in the management account"
    "auditors"        = "Auditors: read-only and security audit everywhere"
    "break-glass"     = "Emergency administrator. No standing members: add for an incident, remove afterwards."
  }

  permission_sets = {
    ReadOnly = {
      description         = "Read-only; denies the common data-read actions (objects, items, queues, log events, function config, secrets, parameters)"
      session_duration    = "PT4H"
      managed_policy_arns = ["arn:aws:iam::aws:policy/ReadOnlyAccess"]
      inline_policy       = local.deny_data_reads
    }
    Developer = {
      description         = "Build and run workloads in non-prod; no users, keys, org changes or audit tampering"
      session_duration    = "PT8H"
      managed_policy_arns = ["arn:aws:iam::aws:policy/PowerUserAccess"]
      inline_policy       = local.developer_guard
    }
    PlatformAdmin = {
      description         = "Administrator in non-prod accounts only"
      session_duration    = "PT1H"
      managed_policy_arns = ["arn:aws:iam::aws:policy/AdministratorAccess"]
      admin               = true
    }
    SecurityAudit = {
      description         = "Security audit and view-only"
      session_duration    = "PT4H"
      managed_policy_arns = ["arn:aws:iam::aws:policy/SecurityAudit", "arn:aws:iam::aws:policy/job-function/ViewOnlyAccess"]
    }
    Billing = {
      description         = "Billing and cost management"
      session_duration    = "PT4H"
      managed_policy_arns = ["arn:aws:iam::aws:policy/job-function/Billing"]
    }
    # The name is exempted by the SCPs (AWSReservedSSO_BreakGlass_*): do not rename.
    BreakGlass = {
      description         = "Emergency administrator; every use is reviewed"
      session_duration    = "PT1H"
      managed_policy_arns = ["arn:aws:iam::aws:policy/AdministratorAccess"]
      admin               = true
    }
  }

  assignments = [
    { group = "developers", permission_set = "ReadOnly", accounts = local.workload },
    { group = "auditors", permission_set = "ReadOnly", accounts = local.workload },
    { group = "developers", permission_set = "Developer", accounts = local.nonprod },
    # Shared accounts hold state, CI roles, the TGW and the audit evidence: treated like prod, i.e. break-glass only, no standing admin.
    { group = "platform-admins", permission_set = "PlatformAdmin", accounts = local.nonprod },
    { group = "security", permission_set = "SecurityAudit", accounts = local.all },
    { group = "auditors", permission_set = "SecurityAudit", accounts = local.all },
    { group = "finance", permission_set = "Billing", accounts = [local.ids.management] },
    # Includes the management account: root sessions (sts:AssumeRoot) are started from there, and SCPs do not apply to it.
    { group = "break-glass", permission_set = "BreakGlass", accounts = concat(local.all, [local.ids.management]) },
  ]
}
