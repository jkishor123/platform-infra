output "queue_url" {
  description = "Queue URL."
  value       = module.queue.queue_url
}

output "queue_arn" {
  description = "Queue ARN."
  value       = module.queue.queue_arn
}

output "dlq_arn" {
  description = "Dead-letter queue ARN."
  value       = module.queue.dlq_arn
}
