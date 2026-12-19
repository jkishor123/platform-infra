mock_provider "aws" {
  mock_resource "aws_ce_anomaly_monitor" {
    defaults = { arn = "arn:aws:ce::111111111111:anomalymonitor/11111111-2222-3333-4444-555555555555" }
  }
}

variables {
  budget_owner_account_id = "999999999999"
  alert_emails            = ["finops@ztask.com"]
  budgets = {
    prod-core = { account_id = "111111111111", limit_usd = 5000 }
    sandbox   = { account_id = "222222222222", limit_usd = 300 }
  }
}

run "one_budget_per_account_filtered_to_that_account_with_80_and_100_percent_alerts" {
  command = apply
  assert {
    condition     = length(aws_budgets_budget.account) == 2 && one(aws_budgets_budget.account["sandbox"].cost_filter).name == "LinkedAccount" && length(one(aws_budgets_budget.account["sandbox"].cost_filter).values) == 1 && contains(one(aws_budgets_budget.account["sandbox"].cost_filter).values, "222222222222") && aws_budgets_budget.account["sandbox"].limit_amount == "300"
    error_message = "each budget is scoped to its own linked account and limit"
  }
  assert {
    condition     = toset([for n in aws_budgets_budget.account["prod-core"].notification : "${n.threshold}-${n.notification_type}"]) == toset(["80-ACTUAL", "100-ACTUAL", "100-FORECASTED"])
    error_message = "80% actual, 100% actual, 100% forecast"
  }
  assert {
    condition     = alltrue([for n in aws_budgets_budget.account["prod-core"].notification : length(n.subscriber_email_addresses) == 1 && contains(n.subscriber_email_addresses, "finops@ztask.com")])
    error_message = "every notification reaches the owner list"
  }
}

run "budgets_are_owned_by_the_management_account_not_by_the_filtered_account" {
  command = apply
  assert {
    condition     = alltrue([for b in aws_budgets_budget.account : b.account_id == "999999999999"])
    error_message = "budget owner is the management account"
  }
}

run "anomaly_monitor_by_service_with_a_usd_threshold" {
  command = apply
  assert {
    condition     = aws_ce_anomaly_monitor.services[0].monitor_dimension == "SERVICE" && aws_ce_anomaly_subscription.daily[0].frequency == "DAILY"
    error_message = "service-level monitor, daily digest"
  }
  assert {
    condition     = jsonencode(sort(tolist(one(one(aws_ce_anomaly_subscription.daily[0].threshold_expression).dimension).values))) == jsonencode(["100"])
    error_message = "default threshold 100 USD"
  }
}

run "anomaly_switch_off_creates_nothing" {
  command = apply
  variables {
    anomaly_monitor_enabled = false
  }
  assert {
    condition     = length(aws_ce_anomaly_monitor.services) == 0 && length(aws_ce_anomaly_subscription.daily) == 0
    error_message = "emulator switch"
  }
}

run "cost_allocation_tags_are_activated_when_listed" {
  command = apply
  variables {
    cost_allocation_tag_keys = ["owner", "cost-center", "env", "pci-scope"]
  }
  assert {
    condition     = length(aws_ce_cost_allocation_tag.this) == 4 && alltrue([for t in aws_ce_cost_allocation_tag.this : t.status == "Active"])
    error_message = "four active cost allocation tags"
  }
}

run "tag_policy_is_report_only" {
  command = apply
  variables {
    tag_policy = { enabled = true, root_id = "r-abcd" }
  }
  assert {
    condition     = aws_organizations_policy.tags[0].type == "TAG_POLICY" && !strcontains(aws_organizations_policy.tags[0].content, "enforced_for") && strcontains(aws_organizations_policy.tags[0].content, "cost-center")
    error_message = "no enforced_for anywhere: non-compliance is reported, nothing is blocked"
  }
  assert {
    condition     = aws_organizations_policy_attachment.tags[0].target_id == "r-abcd"
    error_message = "attached at the organization root"
  }
}

run "tag_policy_off_by_default" {
  command = apply
  assert {
    condition     = length(aws_organizations_policy.tags) == 0
    error_message = "off until TAG_POLICY is an enabled policy type"
  }
}

run "rejects_zero_budget" {
  command = plan
  variables {
    budgets = { x = { account_id = "111111111111", limit_usd = 0 } }
  }
  expect_failures = [var.budgets]
}

run "rejects_no_recipients" {
  command = plan
  variables {
    alert_emails = []
  }
  expect_failures = [var.alert_emails]
}

run "enabled_tag_policy_needs_a_root_id" {
  command = plan
  variables {
    tag_policy = { enabled = true }
  }
  expect_failures = [var.tag_policy]
}
