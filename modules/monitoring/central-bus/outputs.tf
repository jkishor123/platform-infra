output "bus_arn" {
  value = aws_cloudwatch_event_bus.this.arn
}

output "dlq_arn" {
  description = "Dead-letter queue for failed deliveries from the bus rule to the alert topic."
  value       = aws_sqs_queue.dlq.arn
}
