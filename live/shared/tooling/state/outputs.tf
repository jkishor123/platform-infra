output "zones" {
  description = "Bucket and key details per trust zone, used by backend configs and the CI role modules."
  value = { for z, m in module.state : z => {
    bucket_name         = m.bucket_name
    bucket_arn          = m.bucket_arn
    kms_key_arn         = m.kms_key_arn
    replica_bucket_arn  = m.replica_bucket_arn
    replica_kms_key_arn = m.replica_kms_key_arn
    access_log_bucket   = m.access_log_bucket_arn
  } }
}
