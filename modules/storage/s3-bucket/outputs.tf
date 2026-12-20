output "bucket_name" {
  description = "Bucket name."
  value       = aws_s3_bucket.this.bucket
}

output "bucket_arn" {
  description = "Bucket ARN. Grant access with an identity policy on the consumer; this module attaches no Allow statements."
  value       = aws_s3_bucket.this.arn
}

output "ssm_parameter_names" {
  description = "Names of the SSM parameters that were published (empty when publish_to_ssm is false)."
  value       = concat(aws_ssm_parameter.bucket_name[*].name, aws_ssm_parameter.bucket_arn[*].name)
}
