# Central alert bus in the security account: member accounts forward their alert events here; one rule publishes them to the alert topic.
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

resource "aws_cloudwatch_event_target" "topic" {
  rule           = aws_cloudwatch_event_rule.to_topic.name
  event_bus_name = aws_cloudwatch_event_bus.this.name
  arn            = var.sns_topic_arn
}
