# Detective alerts (ADR 0010). EventBridge rules match CloudTrail events and publish to an encrypted SNS topic, optionally also
# forwarding to a central bus. The patterns are written from the documented CloudTrail event shape; they have NOT been proven against real events.
data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region
  tags       = merge(var.tags, { managed-by = "terraform", component = "security-alerts" })

  api_call = "AWS API Call via CloudTrail"

  rules = {
    root_activity = {
      scope       = "all"
      description = "Root user sign-in or any API call made as root"
      pattern = {
        "detail-type" = ["AWS Console Sign In via CloudTrail", local.api_call]
        detail        = { userIdentity = { type = ["Root"] } }
      }
    }
    break_glass_use = {
      scope       = "all"
      description = "Any API call made through the BreakGlass role"
      pattern = {
        "detail-type" = [local.api_call]
        detail        = { userIdentity = { sessionContext = { sessionIssuer = { arn = [{ wildcard = var.break_glass_role_pattern }] } } } }
      }
    }
    pipeline_role_outside_ci = {
      scope       = "all"
      description = "Write calls by the pipeline apply role from a session that did not come from GitHub OIDC (no web identity data)"
      pattern = {
        "detail-type" = [local.api_call]
        detail = {
          readOnly     = [false]
          userIdentity = { sessionContext = { sessionIssuer = { arn = [{ wildcard = var.pipeline_apply_role_pattern }] }, webIdFederationData = { federatedProvider = [{ exists = false }] } } }
        }
      }
    }
    iam_credentials_created = {
      scope       = "global"
      description = "IAM user, login profile or access key created (SCP already denies these: an alert means the SCP is off or bypassed)"
      pattern = {
        source        = ["aws.iam"]
        "detail-type" = [local.api_call]
        detail        = { eventSource = ["iam.amazonaws.com"], eventName = ["CreateUser", "CreateAccessKey", "CreateLoginProfile"] }
      }
    }
    identity_provider_changed = {
      scope       = "global"
      description = "OIDC or SAML identity provider created, changed or deleted"
      pattern = {
        source        = ["aws.iam"]
        "detail-type" = [local.api_call]
        detail = {
          eventSource = ["iam.amazonaws.com"]
          eventName = [
            "CreateOpenIDConnectProvider", "UpdateOpenIDConnectProviderThumbprint", "AddClientIDToOpenIDConnectProvider",
            "RemoveClientIDFromOpenIDConnectProvider", "DeleteOpenIDConnectProvider",
            "CreateSAMLProvider", "UpdateSAMLProvider", "DeleteSAMLProvider"
          ]
        }
      }
    }
    org_policy_or_ou_changed = {
      scope       = "global"
      description = "SCP, OU or account-membership change in AWS Organizations"
      pattern = {
        source        = ["aws.organizations"]
        "detail-type" = [local.api_call]
        detail = {
          eventSource = ["organizations.amazonaws.com"]
          eventName = [
            "CreatePolicy", "UpdatePolicy", "DeletePolicy", "AttachPolicy", "DetachPolicy", "EnablePolicyType", "DisablePolicyType",
            "CreateOrganizationalUnit", "UpdateOrganizationalUnit", "DeleteOrganizationalUnit", "MoveAccount",
            "RemoveAccountFromOrganization", "LeaveOrganization", "CloseAccount"
          ]
        }
      }
    }
    org_access_role_used = {
      scope       = "all"
      description = "Any API call made through the OrganizationAccountAccessRole (the management account's way into a member account; SCPs do not apply to it)"
      pattern = {
        "detail-type" = [local.api_call]
        detail        = { userIdentity = { sessionContext = { sessionIssuer = { arn = [{ wildcard = "*:role/${var.org_access_role_name}" }] } } } }
      }
    }
    root_session_assumed = {
      scope       = "all"
      description = "A root session obtained through AssumeRoot (centralized root access), or credentials issued by the root user"
      pattern = {
        "detail-type" = [local.api_call]
        detail = {
          "$or" = [
            { eventSource = ["sts.amazonaws.com"], eventName = ["AssumeRoot"] },
            { userIdentity = { type = ["AssumedRoot"] } },
            { userIdentity = { sessionContext = { sessionIssuer = { type = ["Root"] } } } },
          ]
        }
      }
    }
    alert_pipeline_tampered = {
      scope       = "all"
      description = "This module's own EventBridge rules or targets disabled, deleted or rewritten; its SNS topic changed or deleted; its KMS key disabled, re-policied or scheduled for deletion"
      pattern = {
        "detail-type" = [local.api_call]
        detail = {
          "$or" = [
            { eventSource = ["events.amazonaws.com"], eventName = ["DisableRule", "DeleteRule", "PutRule"], requestParameters = { name = [{ prefix = "${var.name}-" }] } },
            { eventSource = ["events.amazonaws.com"], eventName = ["PutTargets", "RemoveTargets"], requestParameters = { rule = [{ prefix = "${var.name}-" }] } },
            { eventSource = ["sns.amazonaws.com"], eventName = ["DeleteTopic", "SetTopicAttributes"], requestParameters = { topicArn = [local.topic_arn] } },
            {
              eventSource       = ["kms.amazonaws.com"], eventName = ["DisableKey", "ScheduleKeyDeletion", "PutKeyPolicy", "DisableKeyRotation"],
              requestParameters = { keyId = [{ wildcard = "*${aws_kms_key.topic.key_id}" }, { wildcard = "*alias/${var.name}-${local.region}" }] }
            },
          ]
        }
      }
    }
    identity_center_changed = {
      scope       = "regional"
      description = "Identity Center membership, assignment, permission-set or identity-source change (adding a user to break-glass is a group membership change). CloudTrail records these in the Identity Center home region"
      pattern = {
        "detail-type" = [local.api_call]
        detail = {
          eventSource = ["sso.amazonaws.com", "sso-directory.amazonaws.com", "identitystore.amazonaws.com"]
          eventName = [
            "CreateGroupMembership", "DeleteGroupMembership", "AddMemberToGroup", "RemoveMemberFromGroup",
            "CreateGroup", "DeleteGroup", "CreateUser", "DeleteUser",
            "CreateAccountAssignment", "DeleteAccountAssignment",
            "CreatePermissionSet", "UpdatePermissionSet", "DeletePermissionSet",
            "AttachManagedPolicyToPermissionSet", "AttachCustomerManagedPolicyReferenceToPermissionSet",
            "PutInlinePolicyToPermissionSet", "DeleteInlinePolicyFromPermissionSet", "PutPermissionsBoundaryToPermissionSet",
            "AssociateDirectory", "DisassociateDirectory", "CreateExternalIdPConfigurationForDirectory", "DeleteExternalIdPConfigurationForDirectory",
            "UpdateExternalIdPConfigurationForDirectory", "EnableExternalIdPConfigurationForDirectory", "DisableExternalIdPConfigurationForDirectory"
          ]
        }
      }
    }
    audit_service_tampering = {
      scope       = "regional"
      description = "CloudTrail, Config or GuardDuty switched off or reconfigured"
      pattern = {
        "detail-type" = [local.api_call]
        detail = {
          eventSource = ["cloudtrail.amazonaws.com", "config.amazonaws.com", "guardduty.amazonaws.com"]
          eventName = [
            "StopLogging", "DeleteTrail", "UpdateTrail", "PutEventSelectors", "PutInsightSelectors",
            "StopConfigurationRecorder", "DeleteConfigurationRecorder", "DeleteDeliveryChannel", "PutConfigurationRecorder",
            "DeleteDetector", "UpdateDetector", "DisassociateFromMasterAccount", "DisassociateFromAdministratorAccount", "DeleteMembers"
          ]
        }
      }
    }
  }

  topic_arn    = "arn:${data.aws_partition.current.partition}:sns:${local.region}:${local.account_id}:${var.name}-${local.region}"
  active_rules = { for k, r in local.rules : k => r if r.scope == var.rule_scope || r.scope == "all" }
}

# ---- topic encryption: a CMK, because the AWS-managed SNS key cannot be used by EventBridge ----
data "aws_iam_policy_document" "key" {
  #checkov:skip=CKV_AWS_111:In a KMS key policy Resource "*" means "this key" only; the account-root statement is the standard key administration grant.
  #checkov:skip=CKV_AWS_109:Same: a key policy cannot name another resource, and root-account administration is required to keep the key manageable.
  #checkov:skip=CKV_AWS_356:Same: "*" is the key itself in a key policy.
  statement {
    sid       = "AccountAdmin"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = concat(["arn:${data.aws_partition.current.partition}:iam::${local.account_id}:root"], var.key_admin_arns)
    }
  }
  statement {
    sid       = "EventBridgeAndSnsUseKey"
    actions   = ["kms:GenerateDataKey*", "kms:Decrypt"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com", "sns.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "kms:EncryptionContext:aws:sns:topicArn"
      values   = [local.topic_arn]
    }
  }
  # CloudWatch alarms in OTHER accounts (state / log-archive replication alarms) publish to this topic.
  dynamic "statement" {
    for_each = length(var.alarm_source_account_ids) > 0 ? [1] : []
    content {
      sid       = "CloudWatchAlarmsUseKey"
      actions   = ["kms:GenerateDataKey*", "kms:Decrypt"]
      resources = ["*"]
      principals {
        type        = "Service"
        identifiers = ["cloudwatch.amazonaws.com"]
      }
      condition {
        test     = "StringEquals"
        variable = "kms:EncryptionContext:aws:sns:topicArn"
        values   = [local.topic_arn]
      }
    }
  }
}

resource "aws_kms_key" "topic" {
  description             = "${var.name} alert topic"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.key.json
  tags                    = local.tags
}

resource "aws_kms_alias" "topic" {
  name          = "alias/${var.name}-${local.region}"
  target_key_id = aws_kms_key.topic.key_id
}

resource "aws_sns_topic" "alerts" {
  name              = "${var.name}-${local.region}"
  kms_master_key_id = aws_kms_key.topic.arn
  tags              = local.tags
}

data "aws_iam_policy_document" "topic" {
  statement {
    sid       = "EventBridgePublishesFromThisAccount"
    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.alerts.arn]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
  # Alarms from the state and log-archive accounts (this topic is the destination for their `alarm_actions`; the topic must be in the alarm's region).
  dynamic "statement" {
    for_each = length(var.alarm_source_account_ids) > 0 ? [1] : []
    content {
      sid       = "CloudWatchAlarmsFromNamedAccounts"
      actions   = ["SNS:Publish"]
      resources = [aws_sns_topic.alerts.arn]
      principals {
        type        = "Service"
        identifiers = ["cloudwatch.amazonaws.com"]
      }
      condition {
        test     = "StringEquals"
        variable = "aws:SourceAccount"
        values   = var.alarm_source_account_ids
      }
    }
  }
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["SNS:Publish", "SNS:Subscribe", "SNS:Receive"]
    resources = [aws_sns_topic.alerts.arn]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.topic.json
}

resource "aws_sns_topic_subscription" "email" {
  for_each  = toset(var.alert_emails)
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = each.value
}

# ---- rules ----
resource "aws_cloudwatch_event_rule" "this" {
  for_each      = local.active_rules
  name          = "${var.name}-${each.key}"
  description   = each.value.description
  event_pattern = jsonencode(each.value.pattern)
  tags          = local.tags
}

# A target that cannot deliver (KMS or SNS misconfigured, forwarding role broken) would otherwise drop the alert silently after EventBridge's
# retries. Failed deliveries land in this queue instead. NOT alarmed here: an alarm that publishes to the same topic shares the failure mode.
resource "aws_sqs_queue" "dlq" {
  name                      = "${var.name}-dlq-${local.region}"
  sqs_managed_sse_enabled   = true
  message_retention_seconds = var.dlq_retention_seconds
  tags                      = local.tags
}

data "aws_iam_policy_document" "dlq" {
  statement {
    sid       = "OwnRulesSendFailedEvents"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.dlq.arn]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [for r in aws_cloudwatch_event_rule.this : r.arn]
    }
  }
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["sqs:*"]
    resources = [aws_sqs_queue.dlq.arn]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_sqs_queue_policy" "dlq" {
  queue_url = aws_sqs_queue.dlq.url
  policy    = data.aws_iam_policy_document.dlq.json
}

resource "aws_cloudwatch_event_target" "sns" {
  for_each = aws_cloudwatch_event_rule.this
  rule     = each.value.name
  arn      = aws_sns_topic.alerts.arn
  dead_letter_config {
    arn = aws_sqs_queue.dlq.arn
  }
}

# ---- optional forwarding to the central bus ----
data "aws_iam_policy_document" "forward_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

data "aws_iam_policy_document" "forward" {
  count = var.central_event_bus_arn == null ? 0 : 1
  statement {
    actions   = ["events:PutEvents"]
    resources = [var.central_event_bus_arn]
  }
}

resource "aws_iam_role" "forward" {
  count                = var.central_event_bus_arn == null ? 0 : 1
  name                 = "${var.name}-forward-${local.region}"
  path                 = var.forward_role_path
  permissions_boundary = var.forward_role_permissions_boundary_arn
  assume_role_policy   = data.aws_iam_policy_document.forward_trust.json
  tags                 = local.tags
}

resource "aws_iam_role_policy" "forward" {
  count  = var.central_event_bus_arn == null ? 0 : 1
  name   = "put-events-to-central-bus"
  role   = aws_iam_role.forward[0].id
  policy = data.aws_iam_policy_document.forward[0].json
}

resource "aws_cloudwatch_event_target" "central" {
  for_each = var.central_event_bus_arn == null ? {} : aws_cloudwatch_event_rule.this
  rule     = each.value.name
  arn      = var.central_event_bus_arn
  role_arn = aws_iam_role.forward[0].arn
  dead_letter_config {
    arn = aws_sqs_queue.dlq.arn
  }
}
