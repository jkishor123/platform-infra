output "bucket_name" {
  value = aws_s3_bucket.archive.bucket
}

output "bucket_arn" {
  value = aws_s3_bucket.archive.arn
}

output "kms_key_arn" {
  value = aws_kms_key.archive.arn
}

output "replica_bucket_arn" {
  value = aws_s3_bucket.replica.arn
}

output "replica_kms_key_arn" {
  value = aws_kms_key.replica.arn
}

output "access_log_bucket_arn" {
  value = aws_s3_bucket.logs.arn
}

output "replication_alarm_arns" {
  value = { for k, a in aws_cloudwatch_metric_alarm.replication : k => a.arn }
}
