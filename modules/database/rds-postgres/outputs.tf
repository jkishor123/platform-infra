output "endpoint" {
  description = "DNS name of the instance (no port). Connect with TLS (rds.force_ssl is on) and IAM authentication or the master secret."
  value       = aws_db_instance.this.address
}

output "port" {
  description = "Port of the instance."
  value       = aws_db_instance.this.port
}

output "database_name" {
  description = "Name of the initial database."
  value       = var.database_name
}

output "instance_arn" {
  description = "ARN of the DB instance. For IAM authentication grant rds-db:connect on the matching rds-db ARN (resource id), in the consumer's own identity policy."
  value       = aws_db_instance.this.arn
}

output "resource_id" {
  description = "DbiResourceId, used in rds-db:connect ARNs (arn:aws:rds-db:<region>:<account>:dbuser:<resource id>/<db user>)."
  value       = aws_db_instance.this.resource_id
}

output "security_group_id" {
  description = "Security group of the instance. Rules are added with allowed_security_group_ids, not by editing the group elsewhere."
  value       = aws_security_group.this.id
}

output "master_secret_arn" {
  description = "ARN (an identifier, not the password) of the Secrets Manager secret RDS manages for the master user. Grant secretsmanager:GetSecretValue on it in the consumer's identity policy."
  value       = aws_db_instance.this.master_user_secret[0].secret_arn
}

output "ssm_parameter_names" {
  description = "Names of the SSM parameters that were published (empty when publish_to_ssm is false)."
  value       = sort([for p in aws_ssm_parameter.this : p.name])
}
