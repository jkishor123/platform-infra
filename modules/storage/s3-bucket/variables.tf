variable "team" {
  description = "Owning team (the folder name under live/<env>/<account>/). Prefixes every name and is the first segment of the SSM path."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,28}[a-z0-9]$", var.team))
    error_message = "team must match ^[a-z][a-z0-9-]{1,28}[a-z0-9]$ (lower case, digits, hyphen)."
  }
  validation {
    condition     = !contains(["network", "baseline", "tooling", "security", "log-archive", "access", "shared", "platform", "admin", "root", "org", "aws", "ssm"], var.team)
    error_message = "team is a reserved name (platform layers and AWS-reserved prefixes cannot be team names)."
  }
}

variable "service" {
  description = "Service the bucket belongs to; second segment of the bucket name and of the SSM path."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,28}[a-z0-9]$", var.service))
    error_message = "service must match ^[a-z][a-z0-9-]{1,28}[a-z0-9]$."
  }
}

variable "environment" {
  description = "Environment of the account the stack is deployed to."
  type        = string

  validation {
    condition     = contains(["sandbox", "test", "staging", "prod"], var.environment)
    error_message = "environment must be one of sandbox, test, staging, prod."
  }
}

variable "owner" {
  description = "Accountable owner (a team alias or mailbox, no personal data). Becomes the `owner` tag, which the organization tag policy and cost allocation use."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9@._-]{1,62}$", var.owner))
    error_message = "owner must be 2-63 characters of a-z, 0-9, @ . _ - and start with a letter or digit."
  }
}

variable "name" {
  description = "Short purpose of the bucket (for example uploads). Last part of the bucket name; also the resource segment of the SSM parameter names."
  type        = string
  default     = "data"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,20}[a-z0-9]$", var.name))
    error_message = "name must match ^[a-z][a-z0-9-]{0,20}[a-z0-9]$."
  }
}

variable "data_classification" {
  description = "internal | confidential | pci. `pci` requires kms_key_arn (customer-managed key); the default SSE-S3 is not accepted for cardholder data."
  type        = string
  default     = "internal"

  validation {
    condition     = contains(["internal", "confidential", "pci"], var.data_classification)
    error_message = "data_classification must be internal, confidential or pci."
  }
}

variable "kms_key_arn" {
  description = "Customer-managed KMS key for default encryption (SSE-KMS with S3 Bucket Keys). Null uses SSE-S3 (AES-256). The key policy must allow the bucket's writers and readers; this module does not manage keys."
  type        = string
  default     = null

  validation {
    condition     = var.kms_key_arn == null || can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/[0-9a-f-]+$", coalesce(var.kms_key_arn, "x")))
    error_message = "kms_key_arn must be a KMS key ARN (arn:aws:kms:<region>:<account>:key/<id>), not an alias."
  }
}

variable "noncurrent_version_expiration_days" {
  description = "Days after which noncurrent object versions are deleted (versioning is always on, so this bounds storage cost)."
  type        = number
  default     = 90

  validation {
    condition     = var.noncurrent_version_expiration_days >= 7 && var.noncurrent_version_expiration_days <= 3650
    error_message = "noncurrent_version_expiration_days must be between 7 and 3650."
  }
}

variable "abort_incomplete_multipart_days" {
  description = "Days after which incomplete multipart uploads are aborted."
  type        = number
  default     = 7

  validation {
    condition     = var.abort_incomplete_multipart_days >= 1 && var.abort_incomplete_multipart_days <= 30
    error_message = "abort_incomplete_multipart_days must be between 1 and 30."
  }
}

variable "access_log_target" {
  description = "Optional server-access-log destination: an existing log bucket (not this one) and key prefix. Null disables access logging (data events are in the organization trail for protected buckets; see docs/EXCEPTIONS.md)."
  type = object({
    bucket_name = string
    prefix      = optional(string)
  })
  default = null
}

variable "publish_to_ssm" {
  description = "Publish bucket name and ARN (never secrets) to SSM Parameter Store under /<team>/<service>/<environment>/<name>/<attribute>."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Extra tags. The module always sets team, service, env, owner and managed-by, and those cannot be overridden."
  type        = map(string)
  default     = {}
}
