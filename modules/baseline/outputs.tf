output "config_recorder_enabled" {
  value = var.config_recorder != null
}

output "config_role_arn" {
  value = try(aws_iam_role.config[0].arn, null)
}
