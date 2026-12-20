# Central alert bus in the security account: member accounts forward their alert events here; one rule publishes them to the alert topic.
data "aws_partition" "current" {}

locals {
  tags = merge(var.tags, { managed-by = "terraform", component = "central-alert-bus" })
}

resource "aws_cloudwatch_event_bus" "this" {
  name = var.name
  tags = local.tags
}

data "aws_iam_policy_document" "bus" {
  statement {
    sid       = "OrganizationMembersMayPutEvents"
    actions   = ["events:PutEvents"]
    resources = [aws_cloudwatch_event_bus.this.arn]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalOrgID"
      values   = [var.organization_id]
    }
    # Not every principal of the organization: only the forwarder role the security-alerts module creates in each account.
    # Without this any role or user in any member account (including a compromised workload) could flood or spoof alerts.
    dynamic "condition" {
      for_each = var.forwarder_role_name_pattern == null ? [] : [var.forwarder_role_name_pattern]
      content {
        test     = "ArnLike"
        variable = "aws:PrincipalArn"
        values   = [for path in var.forwarder_role_paths : "arn:${data.aws_partition.current.partition}:iam::*:role${path}${condition.value}"]
      }
    }
  }
}

resource "aws_cloudwatch_event_bus_policy" "this" {
  event_bus_name = aws_cloudwatch_event_bus.this.name
  policy         = data.aws_iam_policy_document.bus.json
}

resource "aws_cloudwatch_event_rule" "to_topic" {
  name           = "${var.name}-to-topic"
  description    = "Every event forwarded by member accounts goes to the alert topic"
  event_bus_name = aws_cloudwatch_event_bus.this.name
  event_pattern  = jsonencode({ "detail-type" = ["AWS API Call via CloudTrail", "AWS Console Sign In via CloudTrail"] })
  tags           = local.tags
}

# Failed deliveries to the topic (KMS or SNS misconfigured) land here instead of vanishing. Not alarmed: an alarm to the same topic shares the failure mode.
resource "aws_sqs_queue" "dlq" {
  name                      = "${var.name}-bus-dlq"
  sqs_managed_sse_enabled   = true
  message_retention_seconds = 1209600
  tags                      = local.tags
}

data "aws_iam_policy_document" "dlq" {
  statement {
    sid       = "BusRuleSendsFailedEvents"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.dlq.arn]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [aws_cloudwatch_event_rule.to_topic.arn]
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

resource "aws_cloudwatch_event_target" "topic" {
  rule           = aws_cloudwatch_event_rule.to_topic.name
  event_bus_name = aws_cloudwatch_event_bus.this.name
  arn            = var.sns_topic_arn
  dead_letter_config {
    arn = aws_sqs_queue.dlq.arn
  }
}
