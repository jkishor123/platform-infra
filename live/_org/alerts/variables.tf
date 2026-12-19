variable "alert_emails" {
  description = "Recipients for the management-account topics (each must confirm the SNS subscription mail)."
  type        = list(string)
  default     = []
}

variable "central_event_bus_arn" {
  description = "Central bus in the security account. Null = network/shared-outputs.json."
  type        = string
  default     = null
}
