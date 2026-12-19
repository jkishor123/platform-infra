output "policy_ids" {
  value = { for n, p in aws_organizations_policy.this : n => p.id }
}

output "attachments" {
  description = "policy -> target labels attached (ids are in state)"
  value       = { for n, p in var.policies : n => keys(p.targets) }
}
