output "budget_names" {
  value = { for k, b in aws_budgets_budget.account : k => b.name }
}

output "anomaly_monitor_arn" {
  value = try(aws_ce_anomaly_monitor.services[0].arn, null)
}

output "tag_policy_id" {
  value = try(aws_organizations_policy.tags[0].id, null)
}
