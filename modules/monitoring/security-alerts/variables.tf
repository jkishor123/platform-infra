variable "name" {
  description = "Prefix for resource names."
  type        = string
  default     = "security-alerts"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,30}$", var.name))
    error_message = "lowercase letters, digits, hyphens."
  }
}

variable "rule_scope" {
  description = "global = IAM/Organizations/sign-in events (CloudTrail delivers these to us-east-1 only), regional = audit-service tampering, all = rules valid in any region (root use, break-glass, pipeline role outside CI). Instantiate once per region: global+all in us-east-1, regional+all in each other allowed region."
  type        = string
  validation {
    condition     = contains(["global", "regional", "all"], var.rule_scope)
    error_message = "rule_scope must be global, regional or all."
  }
}

variable "alert_emails" {
  description = "Email subscribers of the alert topic (each must confirm the subscription). Empty = topic only."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for e in var.alert_emails : can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", e))])
    error_message = "alert_emails must be email addresses."
  }
}

variable "break_glass_role_pattern" {
  description = "Wildcard matched against the role that made an API call. Must keep matching the BreakGlass permission set (ADR 0008)."
  type        = string
  default     = "*AWSReservedSSO_BreakGlass_*"
  validation {
    condition     = length(var.break_glass_role_pattern) > 4 && var.break_glass_role_pattern != "*"
    error_message = "a bare * would alert on every call."
  }
}

variable "pipeline_apply_role_pattern" {
  description = "Wildcard for the pipeline apply role (ADR 0004)."
  type        = string
  default     = "*:role/tf-apply"
}

variable "central_event_bus_arn" {
  description = "Optional event bus in the security account that every alert is also forwarded to (central view). Null = alerts stay in this account."
  type        = string
  default     = null
  validation {
    condition     = var.central_event_bus_arn == null || can(regex("^arn:aws:events:[a-z0-9-]+:[0-9]{12}:event-bus/.+$", var.central_event_bus_arn))
    error_message = "must be an EventBridge event bus ARN."
  }
}

variable "key_admin_arns" {
  description = "Extra principals allowed to administer the topic's KMS key (the account root always can)."
  type        = list(string)
  default     = []
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "alarm_source_account_ids" {
  description = "Accounts whose CloudWatch alarms may publish to this topic (e.g. tooling and log-archive replication alarms). Empty = only EventBridge can publish."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for a in var.alarm_source_account_ids : can(regex("^[0-9]{12}$", a))])
    error_message = "12-digit account ids."
  }
}
