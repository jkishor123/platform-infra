output "role_arn" {
  description = "ARN of the role. Hand it to the service that assumes it (for example an EKS Pod Identity association)."
  value       = aws_iam_role.this.arn
}

output "role_name" {
  description = "Name of the role (the path is not part of the name)."
  value       = aws_iam_role.this.name
}

output "role_path" {
  description = "IAM path of the role: <path_root>teams/<team>/."
  value       = aws_iam_role.this.path
}

output "ssm_parameter_names" {
  description = "Names of the SSM parameters that were published (empty when publish_to_ssm is false)."
  value       = sort([for p in aws_ssm_parameter.this : p.name])
}
