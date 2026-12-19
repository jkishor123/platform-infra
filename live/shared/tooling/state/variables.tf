variable "org_id" {
  description = "Organization id from live/_org output organization_id."
  type        = string
}

variable "root_id" {
  description = "Organization root id from live/_org output root_id."
  type        = string
}

variable "ou_ids" {
  description = "OU ids from live/_org output ou_ids (keys: prod, non-prod)."
  type        = map(string)
  validation {
    condition     = alltrue([for k in ["prod", "non-prod"] : contains(keys(var.ou_ids), k)])
    error_message = "ou_ids must contain prod and non-prod."
  }
}

variable "management_account_id" {
  type = string
}

variable "tooling_account_id" {
  description = "Account this stack runs in (shared-tooling)."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.tooling_account_id))
    error_message = "tooling_account_id must be 12 digits."
  }
}

variable "name_prefix" {
  type    = string
  default = "ztask-tfstate"
}

variable "alarm_actions" {
  description = "SNS topic ARNs for the state replication alarms. Empty until the Phase 3d alert topic exists."
  type        = list(string)
  default     = []
}
