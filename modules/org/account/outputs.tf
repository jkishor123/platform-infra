output "id" {
  description = "AWS account id."
  value       = aws_organizations_account.this.id
}

output "arn" {
  value = aws_organizations_account.this.arn
}

output "name" {
  value = aws_organizations_account.this.name
}

output "environment" {
  value = var.environment
}

output "ou_id" {
  description = "Parent (OU or root) id the account was placed in."
  value       = aws_organizations_account.this.parent_id
}

output "access_role_arn" {
  description = "Role later phases assume to bootstrap the account."
  value       = "arn:aws:iam::${aws_organizations_account.this.id}:role/${var.role_name}"
}
