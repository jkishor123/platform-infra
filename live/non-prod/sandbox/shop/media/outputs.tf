output "bucket_name" {
  description = "Bucket name."
  value       = module.bucket.bucket_name
}

output "bucket_arn" {
  description = "Bucket ARN."
  value       = module.bucket.bucket_arn
}
