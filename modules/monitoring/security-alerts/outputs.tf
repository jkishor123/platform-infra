output "topic_arn" {
  value = aws_sns_topic.alerts.arn
}

output "kms_key_arn" {
  value = aws_kms_key.topic.arn
}

output "rule_names" {
  description = "Active rule names by key."
  value       = { for k, r in aws_cloudwatch_event_rule.this : k => r.name }
}

output "rule_patterns" {
  description = "Active event patterns (decoded) by key, for review and tests."
  value       = { for k, r in aws_cloudwatch_event_rule.this : k => jsondecode(r.event_pattern) }
}

output "dlq_arn" {
  description = "Dead-letter queue for failed deliveries of every rule target. Look here when an expected alert never arrived."
  value       = aws_sqs_queue.dlq.arn
}
