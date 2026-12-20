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
  description = "global = IAM/Organizations/sign-in events (CloudTrail delivers these to us-east-1 only), regional = audit-service tampering and Identity Center changes (recorded in the Identity Center home region), all = rules valid in any region (root use and root sessions, break-glass, OrganizationAccountAccessRole, pipeline role outside CI, tampering with these alert rules). Instantiate once per region: global+all in us-east-1, regional+all in each other allowed region."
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

variable "org_access_role_name" {
  description = "Name of the role the management account uses to enter member accounts (created by Organizations for accounts it creates). Any use alerts."
  type        = string
  default     = "OrganizationAccountAccessRole"
  validation {
    condition     = can(regex("^[A-Za-z0-9+=,.@_-]{1,64}$", var.org_access_role_name))
    error_message = "a valid IAM role name."
  }
}

variable "dlq_retention_seconds" {
  description = "How long failed alert deliveries stay in the dead-letter queue (SQS maximum is 14 days)."
  type        = number
  default     = 1209600
  validation {
    condition     = var.dlq_retention_seconds >= 86400 && var.dlq_retention_seconds <= 1209600
    error_message = "between 1 and 14 days."
  }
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

variable "forward_role_path" {
  description = "IAM path of the forwarding role. Member accounts' pipeline role (ADR 0004) may only create roles under its workload path (default /workload/), so member stacks set it; the central bus must allow the same path (central-bus `forwarder_role_path`)."
  type        = string
  default     = "/"
  validation {
    condition     = can(regex("^/([A-Za-z0-9+=,.@_-]+/)*$", var.forward_role_path))
    error_message = "an IAM path: / or /segment/."
  }
}

variable "forward_role_permissions_boundary_arn" {
  description = "Permissions boundary of the forwarding role. The member pipeline role may only create roles that carry its boundary (tf-apply-boundary), so member stacks set it. Null = none (management/security accounts)."
  type        = string
  default     = null
  validation {
    condition     = var.forward_role_permissions_boundary_arn == null || can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:policy/([A-Za-z0-9+=,.@_-]+/)*[A-Za-z0-9+=,.@_-]+$", var.forward_role_permissions_boundary_arn))
    error_message = "an IAM policy ARN."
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
