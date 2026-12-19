variable "archive_bucket_name" {
  description = "Output `bucket_name` of live/shared/log-archive/archive."
  type        = string
}

variable "archive_kms_key_arn" {
  description = "Output `kms_key_arn` of live/shared/log-archive/archive."
  type        = string
}

variable "state_bucket_arns" {
  description = "State buckets (live/shared/tooling/state output `zones`) whose object-level events are logged."
  type        = list(string)
  default     = []
}

variable "access_analyzer_enabled" {
  description = "Keep true for real accounts; false only for emulator runs."
  type        = bool
  default     = true
}

variable "securityhub_enabled" {
  description = "Keep true for real accounts; false only for emulator runs."
  type        = bool
  default     = true
}

variable "guardduty_organization_enabled" {
  description = "Keep true for real accounts; false only for emulator runs."
  type        = bool
  default     = true
}

variable "config_aggregator_enabled" {
  description = "Keep true for real accounts; false only for emulator runs."
  type        = bool
  default     = true
}
