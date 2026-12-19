variable "github_org" {
  type = string
}

variable "github_repo" {
  type = string
}

variable "allow_placeholder_repo" {
  description = "Emulator-only. Must stay false for real AWS."
  type        = bool
  default     = false
}

variable "tooling_account_id" {
  type = string
}

variable "management_account_id" {
  type = string
}

variable "zones" {
  description = "Output `zones` of live/shared/tooling/state."
  type = map(object({
    bucket_arn          = string
    kms_key_arn         = string
    replica_bucket_arn  = string
    replica_kms_key_arn = string
  }))
  validation {
    condition     = alltrue([for z in ["org", "nonprod", "prod"] : contains(keys(var.zones), z)])
    error_message = "zones must contain org, nonprod and prod."
  }
}
