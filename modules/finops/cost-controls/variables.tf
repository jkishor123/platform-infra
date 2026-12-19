variable "budgets" {
  description = "Monthly budget per linked account (account name -> id and limit in USD). Used with a LinkedAccount cost filter, so this runs in the management account."
  type = map(object({
    account_id = string
    limit_usd  = number
  }))
  default = {}
  validation {
    condition     = alltrue([for b in values(var.budgets) : b.limit_usd > 0 && can(regex("^[0-9]{12}$", b.account_id))])
    error_message = "each budget needs a positive limit_usd and a 12-digit account_id."
  }
}

variable "alert_emails" {
  description = "Recipients of budget and anomaly alerts (max 10). Budgets require at least one."
  type        = list(string)
  validation {
    condition     = length(var.alert_emails) >= 1 && length(var.alert_emails) <= 10 && alltrue([for e in var.alert_emails : can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", e))])
    error_message = "1 to 10 valid email addresses."
  }
}

variable "anomaly_monitor_enabled" {
  description = "Org-level cost anomaly monitor (by service) and daily email subscription. Keep true; false only for emulators that lack Cost Explorer."
  type        = bool
  default     = true
}

variable "anomaly_threshold_usd" {
  description = "Alert on anomalies whose total impact is at least this many USD."
  type        = number
  default     = 100
  validation {
    condition     = var.anomaly_threshold_usd > 0
    error_message = "must be positive."
  }
}

variable "cost_allocation_tag_keys" {
  description = "Tag keys to activate for cost allocation. A key must already exist on some resource/account or AWS rejects it. Empty = none."
  type        = list(string)
  default     = []
}

variable "tag_policy" {
  description = "Organization tag policy (REPORT-ONLY: no enforced_for, so it flags non-compliance but blocks nothing). Needs TAG_POLICY in the organization's enabled policy types."
  type = object({
    enabled   = bool
    root_id   = optional(string)
    tag_keys  = optional(list(string), ["owner", "cost-center", "env", "pci-scope"])
    policy_id = optional(string, "tag-standards")
  })
  default = { enabled = false }
  validation {
    condition     = !var.tag_policy.enabled || (var.tag_policy.root_id != null && can(regex("^r-[0-9a-z]{4,32}$", coalesce(var.tag_policy.root_id, "x"))))
    error_message = "enabled tag_policy needs root_id (r-...)."
  }
}

variable "budget_owner_account_id" {
  description = "Account that owns the budgets: the management account (budgets filter by linked account). Passed explicitly so it never depends on provider account auto-detection."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.budget_owner_account_id))
    error_message = "must be a 12-digit account id."
  }
}
