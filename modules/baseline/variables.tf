variable "account_alias" {
  description = "IAM account alias (globally unique). Null leaves it unmanaged."
  type        = string
  default     = null
  validation {
    condition     = var.account_alias == null || can(regex("^[a-z0-9]([a-z0-9-]{1,61})[a-z0-9]$", coalesce(var.account_alias, "x")))
    error_message = "alias must be 3-63 chars of lowercase letters, digits, hyphens; not starting or ending with a hyphen."
  }
}

variable "password_min_length" {
  description = "IAM password policy minimum. PCI DSS v4 requires at least 12; IAM users are denied by SCP anyway, this covers any that pre-exist."
  type        = number
  default     = 14
  validation {
    condition     = var.password_min_length >= 12 && var.password_min_length <= 128
    error_message = "must be between 12 and 128 (PCI DSS v4 req 8.3.6)."
  }
}

variable "config_recorder" {
  description = "AWS Config recording to the central archive. Null disables it. delivery_bucket and kms_key_arn come from the log-archive stack."
  type = object({
    delivery_bucket = string
    kms_key_arn     = optional(string)
    key_prefix      = optional(string, "config")
    # continuous for prod/PCI, daily for non-prod (cost, ADR 0007)
    frequency = optional(string, "CONTINUOUS")
    # IAM and other global resource types are recorded in ONE region only (the home region); set false in any other region
    record_global_resource_types = optional(bool, true)
  })
  default = null
  validation {
    condition     = var.config_recorder == null || contains(["CONTINUOUS", "DAILY"], try(var.config_recorder.frequency, "CONTINUOUS"))
    error_message = "frequency must be CONTINUOUS or DAILY."
  }
}

variable "tags" {
  type    = map(string)
  default = {}
}
