variable "bucket_name" {
  description = "Archive bucket name (globally unique)."
  type        = string
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{2,48}[a-z0-9]$", var.bucket_name))
    error_message = "must be a valid S3 bucket name of at most 50 characters (the replica and log buckets add -replica / -rlogs)."
  }
}

variable "organization_id" {
  description = "AWS Organization id (o-...). Only this organization's services may write."
  type        = string
  validation {
    condition     = can(regex("^o-[a-z0-9]{10,32}$", var.organization_id))
    error_message = "must look like o-xxxxxxxxxx."
  }
}

variable "management_account_id" {
  description = "Management account id (the org trail's AWSLogs/<id> prefix)."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.management_account_id))
    error_message = "must be a 12-digit account id."
  }
}

variable "trail_owner_account_id" {
  description = "Account that creates the organization trail (delegated admin = shared-security)."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.trail_owner_account_id))
    error_message = "must be a 12-digit account id."
  }
}

variable "trail_name" {
  type    = string
  default = "org-trail"
}

variable "retention_days" {
  description = "Object Lock (GOVERNANCE) default retention and the earliest expiry. 395 = 13 months (PCI DSS 10.5.1: 12 months, 3 immediately available)."
  type        = number
  default     = 395
  validation {
    condition     = var.retention_days >= 365
    error_message = "PCI DSS v4 requires at least 12 months of audit log history."
  }
}

variable "hot_days" {
  description = "Days in the Standard storage class before moving to Glacier Instant Retrieval (PCI: at least 3 months immediately available)."
  type        = number
  default     = 95
  validation {
    condition     = var.hot_days >= 90
    error_message = "at least 90 days must remain immediately available."
  }
}

variable "break_glass_principal_arns" {
  description = "Only these principals may bypass governance retention (ArnLike patterns)."
  type        = list(string)
  default     = ["arn:aws:iam::*:role/aws-reserved/sso.amazonaws.com/*/AWSReservedSSO_BreakGlass_*"]
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "pipeline_principal_arns" {
  description = "Roles that may change the bucket POLICY (so this stack can be maintained by the pipeline). They can never bypass retention, change Object Lock, or delete the bucket: that stays break-glass only."
  type        = list(string)
  default     = ["arn:aws:iam::*:role/tf-apply"]
}

variable "member_account_ids" {
  description = "Organization account ids allowed to deliver Config/flow logs by aws:SourceAccount (the documented condition). Complements aws:SourceOrgID, which not every service sets. Add new accounts here."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for a in var.member_account_ids : can(regex("^[0-9]{12}$", a))])
    error_message = "12-digit account ids."
  }
}

variable "reader_role_arns" {
  description = "Exact role ARNs (no wildcards) that may read and decrypt the archive: security investigators / Athena."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for a in var.reader_role_arns : can(regex("^arn:aws:iam::[0-9]{12}:role/", a)) && !strcontains(a, "*")])
    error_message = "must be exact IAM role ARNs."
  }
}

variable "replica_bucket_name" {
  description = "Backup-region (eu-west-3) replica bucket. Null = <bucket_name>-replica."
  type        = string
  default     = null
}

variable "alarm_actions" {
  description = "SNS topic ARNs notified when replication fails or lags (and when it recovers). Empty = alarms exist but notify nobody; wire the Phase 3d topic here."
  type        = list(string)
  default     = []
}

variable "access_log_retention_days" {
  description = "How long S3 server access logs of the archive buckets are kept."
  type        = number
  default     = 365
  validation {
    condition     = var.access_log_retention_days >= 90
    error_message = "Keep access logs at least 90 days."
  }
}

variable "access_logging_enabled" {
  description = "Server access logs for the archive and replica. Keep true. False only for emulators that reject PutBucketLogging on a bucket-owner-enforced target (Moto)."
  type        = bool
  default     = true
}
