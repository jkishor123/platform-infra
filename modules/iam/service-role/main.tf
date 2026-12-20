data "aws_caller_identity" "this" {}

locals {
  account_id = data.aws_caller_identity.this.account_id
  role_name  = "${var.team}-${var.service}-${var.name}-${var.environment}"
  role_path  = "${var.path_root}teams/${var.team}/"
  ssm_prefix = "/${var.team}/${var.service}/${var.environment}/${var.name}"
  # EKS Pod Identity needs sts:TagSession in addition to sts:AssumeRole.
  trust_actions = contains(var.trusted_services, "pods.eks.amazonaws.com") ? ["sts:AssumeRole", "sts:TagSession"] : ["sts:AssumeRole"]
  tags = merge(var.tags, {
    team         = var.team
    service      = var.service
    env          = var.environment
    owner        = var.owner
    "managed-by" = "terraform"
  })
}

data "aws_iam_policy_document" "trust" {
  statement {
    sid     = "TrustServices"
    effect  = "Allow"
    actions = local.trust_actions
    principals {
      type        = "Service"
      identifiers = var.trusted_services
    }
    # Confused-deputy guard: only this account's resources may use the role through the service.
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "this" {
  name                 = local.role_name
  path                 = local.role_path
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  permissions_boundary = var.permissions_boundary_arn
  max_session_duration = var.max_session_duration
  tags                 = local.tags

  lifecycle {
    precondition {
      condition     = var.permissions_boundary_arn != null && var.permissions_boundary_arn != ""
      error_message = "A permissions boundary is required: this module never creates an unbounded role."
    }
    precondition {
      condition     = can(regex("^arn:aws[a-z-]*:iam::${local.account_id}:policy/", var.permissions_boundary_arn))
      error_message = "permissions_boundary_arn must be a policy in this account (a boundary from another account is not accepted)."
    }
    precondition {
      condition     = length(local.role_name) <= 64
      error_message = "The role name <team>-<service>-<name>-<environment> must be at most 64 characters; shorten team, service or name."
    }
  }
}

data "aws_iam_policy_document" "inline" {
  count = length(var.policy_statements) > 0 ? 1 : 0
  dynamic "statement" {
    for_each = var.policy_statements
    content {
      sid       = statement.value.sid
      effect    = "Allow"
      actions   = statement.value.actions
      resources = statement.value.resources
      dynamic "condition" {
        for_each = statement.value.conditions
        content {
          test     = condition.value.test
          variable = condition.value.variable
          values   = condition.value.values
        }
      }
    }
  }
}

resource "aws_iam_role_policy" "inline" {
  count  = length(var.policy_statements) > 0 ? 1 : 0
  name   = "inline"
  role   = aws_iam_role.this.id
  policy = data.aws_iam_policy_document.inline[0].json
}

resource "aws_ssm_parameter" "this" {
  #checkov:skip=CKV2_AWS_34:Values are a role ARN and name, not secrets; consumers read them without KMS permissions. Secrets never go here.
  for_each = var.publish_to_ssm ? {
    role_arn  = aws_iam_role.this.arn
    role_name = aws_iam_role.this.name
  } : {}
  name  = "${local.ssm_prefix}/${each.key}"
  type  = "String"
  value = each.value
  tags  = local.tags
}
