variable "organization_id" {
  description = "Output `organization_id` of live/_org."
  type        = string
}

variable "management_account_id" {
  description = "Output `management_account_id` of live/_org."
  type        = string
}

variable "security_account_id" {
  description = "Account id of shared-security (owner of the organization trail)."
  type        = string
}

variable "bucket_name" {
  type    = string
  default = null
}

variable "retention_days" {
  type    = number
  default = 395
}

variable "member_account_ids" {
  description = "All organization account ids (output `accounts` of live/_org): used for the aws:SourceAccount delivery path."
  type        = list(string)
  default     = []
}

variable "reader_role_arns" {
  description = "Exact role ARNs allowed to read and decrypt the archive (e.g. the SecurityAudit role in shared-security)."
  type        = list(string)
  default     = []
}

variable "alarm_actions" {
  description = "SNS topic ARNs for the archive replication alarms. Empty until the Phase 3d alert topic exists."
  type        = list(string)
  default     = []
}

variable "access_logging_enabled" {
  description = "Keep true. False only for the Moto emulator run."
  type        = bool
  default     = true
}
