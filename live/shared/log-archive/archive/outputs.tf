output "bucket_name" {
  value = module.archive.bucket_name
}

output "bucket_arn" {
  value = module.archive.bucket_arn
}

output "kms_key_arn" {
  value = module.archive.kms_key_arn
}

output "replica_bucket_arn" {
  value = module.archive.replica_bucket_arn
}

output "replica_kms_key_arn" {
  value = module.archive.replica_kms_key_arn
}
