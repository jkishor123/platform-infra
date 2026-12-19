variable "alert_emails" {
  description = "Security alert recipients (each must confirm the SNS subscription mail). Use a monitored shared mailbox."
  type        = list(string)
  default     = []
}

variable "organization_id" {
  description = "Organization id. Null = derived from organization_arn in network/shared-outputs.json."
  type        = string
  default     = null
}

variable "alarm_source_account_ids" {
  description = "Accounts whose CloudWatch alarms (state-bucket and log-archive replication) may publish to the regional topics. Set to [shared-tooling id, shared-log-archive id] once those accounts exist, then set their alarm_actions to the matching regional topic ARN (output topic_arns)."
  type        = list(string)
  default     = []
}
