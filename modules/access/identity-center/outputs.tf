output "group_ids" {
  value = { for n, g in aws_identitystore_group.this : n => g.group_id }
}

output "permission_set_arns" {
  value = { for n, p in aws_ssoadmin_permission_set.this : n => p.arn }
}

output "assignment_count" {
  value = length(aws_ssoadmin_account_assignment.this)
}

output "assignments" {
  description = "Every group/permission-set/account assignment (key -> details), for review and tests."
  value       = { for k, a in aws_ssoadmin_account_assignment.this : k => { account = a.target_id, permission_set = local.assignments[k].permission_set, group = local.assignments[k].group } }
}
