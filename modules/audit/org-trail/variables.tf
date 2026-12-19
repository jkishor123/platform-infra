variable "trail_name" {
  type    = string
  default = "org-trail"
}

variable "archive_bucket_name" {
  type = string
}

variable "archive_kms_key_arn" {
  type = string
  validation {
    condition     = can(regex("^arn:aws:kms:[a-z0-9-]+:[0-9]{12}:key/", var.archive_kms_key_arn))
    error_message = "must be a KMS key ARN."
  }
}

variable "data_event_bucket_arns" {
  description = "Buckets whose object-level (data) events are logged: the Terraform state buckets (ADR 0005). Object-level logging for every bucket is too costly; extend per PCI scope."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for a in var.data_event_bucket_arns : startswith(a, "arn:aws:s3:::")])
    error_message = "must be S3 bucket ARNs."
  }
}

variable "config_aggregator_enabled" {
  description = "Organization-wide Config aggregator (needs the config delegated admin registration)."
  type        = bool
  default     = true
}

variable "tags" {
  type    = map(string)
  default = {}
}
