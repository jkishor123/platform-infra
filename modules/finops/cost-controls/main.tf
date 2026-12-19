# Cost controls (ADR 0010): per-account budgets, org anomaly monitor, cost-allocation tags, report-only tag policy.
resource "aws_budgets_budget" "account" {
  for_each     = var.budgets
  account_id   = var.budget_owner_account_id
  name         = "monthly-${each.key}"
  budget_type  = "COST"
  limit_amount = tostring(each.value.limit_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  cost_filter {
    name   = "LinkedAccount"
    values = [each.value.account_id]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = var.alert_emails
  }
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = var.alert_emails
  }
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = var.alert_emails
  }
}

resource "aws_ce_anomaly_monitor" "services" {
  count             = var.anomaly_monitor_enabled ? 1 : 0
  name              = "services"
  monitor_type      = "DIMENSIONAL"
  monitor_dimension = "SERVICE"
}

resource "aws_ce_anomaly_subscription" "daily" {
  count            = var.anomaly_monitor_enabled ? 1 : 0
  name             = "daily-anomalies"
  frequency        = "DAILY"
  monitor_arn_list = [aws_ce_anomaly_monitor.services[0].arn]

  threshold_expression {
    dimension {
      key           = "ANOMALY_TOTAL_IMPACT_ABSOLUTE"
      match_options = ["GREATER_THAN_OR_EQUAL"]
      values        = [tostring(var.anomaly_threshold_usd)]
    }
  }

  dynamic "subscriber" {
    for_each = toset(var.alert_emails)
    content {
      type    = "EMAIL"
      address = subscriber.value
    }
  }
}

resource "aws_ce_cost_allocation_tag" "this" {
  for_each = toset(var.cost_allocation_tag_keys)
  tag_key  = each.value
  status   = "Active"
}

resource "aws_organizations_policy" "tags" {
  count = var.tag_policy.enabled ? 1 : 0
  name  = var.tag_policy.policy_id
  type  = "TAG_POLICY"
  content = jsonencode({
    tags = { for k in var.tag_policy.tag_keys : k => { tag_key = { "@@assign" = k } } }
  })
}

resource "aws_organizations_policy_attachment" "tags" {
  count     = var.tag_policy.enabled ? 1 : 0
  policy_id = aws_organizations_policy.tags[0].id
  target_id = var.tag_policy.root_id
}
