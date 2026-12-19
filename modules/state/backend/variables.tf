variable "name" {
  description = "Primary state bucket name (globally unique), e.g. ztask-tfstate-nonprod-<account-id>."
  type        = string
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{2,50}[a-z0-9]$", var.name))
    error_message = "Invalid S3 bucket name (max 56 characters: the access-log bucket adds '-logs')."
  }
}

variable "replica_name" {
  description = "Replica bucket name in the backup region."
  type        = string
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{2,54}[a-z0-9]$", var.replica_name)) && var.replica_name != var.name
    error_message = "replica_name must be a valid bucket name different from name."
  }
}

variable "org_id" {
  description = "AWS Organization id (o-xxxx). Principals outside it are denied."
  type        = string
  validation {
    condition     = can(regex("^o-[a-z0-9]{10,32}$", var.org_id))
    error_message = "org_id must look like o-xxxxxxxxxx."
  }
}

variable "allowed_org_paths" {
  description = "AWS Organizations paths allowed to use the zone, e.g. [\"o-abc/r-ab12/ou-ab12-prod0001/*\"]. Grows with accounts without policy edits."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for p in var.allowed_org_paths : can(regex("^o-[a-z0-9]+/r-[a-z0-9]+/.+/\\*$", p))])
    error_message = "Each path must look like o-xxx/r-xxx/ou-xxx/*."
  }
}

variable "allowed_account_ids" {
  description = "Explicit account ids allowed to use the zone (control-plane zone)."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for a in var.allowed_account_ids : can(regex("^[0-9]{12}$", a))])
    error_message = "Account ids must be 12 digits."
  }
}

variable "noncurrent_expiration_days" {
  description = "How long old state versions are kept (audit/recovery window)."
  type        = number
  default     = 90
  validation {
    condition     = var.noncurrent_expiration_days >= 30
    error_message = "Keep at least 30 days of state history."
  }
}

variable "object_lock_retention_days" {
  description = "Governance-mode default retention on state versions. Must be shorter than noncurrent_expiration_days or lifecycle could never expire old versions."
  type        = number
  default     = 30
  validation {
    condition     = var.object_lock_retention_days >= 1 && var.object_lock_retention_days < var.noncurrent_expiration_days
    error_message = "object_lock_retention_days must be at least 1 and below noncurrent_expiration_days."
  }
}

variable "access_log_retention_days" {
  description = "How long S3 server access logs are kept."
  type        = number
  default     = 365
  validation {
    condition     = var.access_log_retention_days >= 90
    error_message = "Keep access logs at least 90 days."
  }
}

variable "alarm_actions" {
  description = "SNS topic ARNs notified by the replication alarms (on ALARM and OK). Empty = alarms exist but notify nobody; wire Phase 3d's topic here."
  type        = list(string)
  default     = []
}

variable "tags" {
  type    = map(string)
  default = {}
}

check "zone_is_not_open" {
  assert {
    condition     = length(var.allowed_org_paths) + length(var.allowed_account_ids) > 0
    error_message = "Set allowed_org_paths or allowed_account_ids: a state zone with no allowed principals is useless."
  }
}
