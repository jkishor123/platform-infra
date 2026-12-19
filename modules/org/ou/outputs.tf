output "ou_ids" {
  description = "OU name -> OU id."
  value       = { for name, ou in aws_organizations_organizational_unit.this : name => ou.id }
}

output "env_to_ou_id" {
  description = "Environment name -> parent id (OU id, or the root id for 'shared'). Feed to the account module."
  value = merge(
    { for env, ou in var.environments : env => aws_organizations_organizational_unit.this[ou].id },
    var.shared_at_root ? { shared = var.root_id } : {}
  )
}
