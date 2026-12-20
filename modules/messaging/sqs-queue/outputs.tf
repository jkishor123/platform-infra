output "queue_url" {
  description = "URL of the main queue."
  value       = aws_sqs_queue.this.url
}

output "queue_arn" {
  description = "ARN of the main queue. Grant access with an identity policy on the producer or consumer; this module attaches no Allow statements."
  value       = aws_sqs_queue.this.arn
}

output "dlq_url" {
  description = "URL of the dead-letter queue."
  value       = aws_sqs_queue.dlq.url
}

output "dlq_arn" {
  description = "ARN of the dead-letter queue. Alarm on ApproximateNumberOfMessagesVisible > 0 in the consuming team's own stack."
  value       = aws_sqs_queue.dlq.arn
}

output "ssm_parameter_names" {
  description = "Names of the SSM parameters that were published (empty when publish_to_ssm is false)."
  value       = sort([for p in aws_ssm_parameter.this : p.name])
}
