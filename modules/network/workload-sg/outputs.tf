output "id" {
  description = "Security group id, to attach to the workload."
  value       = aws_security_group.this.id
}

output "arn" {
  description = "Security group ARN."
  value       = aws_security_group.this.arn
}

output "name" {
  description = "Generated security group name (prefix plus unique suffix)."
  value       = aws_security_group.this.name
}

output "tags" {
  description = "Tags applied (including the required owner, cost-center, env, pci-scope)."
  value       = local.tags
}
