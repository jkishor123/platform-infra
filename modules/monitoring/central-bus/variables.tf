variable "name" {
  type    = string
  default = "security-alerts"
}

variable "organization_id" {
  description = "Only principals of this organization may put events on the bus."
  type        = string
  validation {
    condition     = can(regex("^o-[a-z0-9]{10,32}$", var.organization_id))
    error_message = "must be an organization id (o-...)."
  }
}

variable "forwarder_role_name_pattern" {
  description = "Only IAM roles whose name matches this pattern (in any organization account) may put events on the bus: the forwarder role created by the security-alerts module is `<name>-forward-<region>`. Null = any principal of the organization (the old, weaker behaviour; keep non-null)."
  type        = string
  default     = "security-alerts-forward-*"
  validation {
    condition     = var.forwarder_role_name_pattern == null ? true : (can(regex("^[A-Za-z0-9+=,.@_*?-]{3,64}$", var.forwarder_role_name_pattern)) && !can(regex("^[*?]+$", var.forwarder_role_name_pattern)))
    error_message = "a role-name pattern with at least some literal characters (a bare * would allow every role)."
  }
}

variable "forwarder_role_paths" {
  description = "IAM paths under which a forwarder role may live (the security-alerts module's `forward_role_path`): / for the management and security accounts, /workload/ for member accounts (their pipeline may only create roles there)."
  type        = list(string)
  default     = ["/", "/workload/"]
  validation {
    condition     = length(var.forwarder_role_paths) > 0 && alltrue([for p in var.forwarder_role_paths : can(regex("^/([A-Za-z0-9+=,.@_-]+/)*$", p))])
    error_message = "at least one IAM path: / or /segment/."
  }
}

variable "sns_topic_arn" {
  description = "Topic every forwarded alert is published to (the security account's alert topic)."
  type        = string
  validation {
    condition     = can(regex("^arn:aws:sns:[a-z0-9-]+:[0-9]{12}:.+$", var.sns_topic_arn))
    error_message = "must be an SNS topic ARN."
  }
}

variable "tags" {
  type    = map(string)
  default = {}
}
