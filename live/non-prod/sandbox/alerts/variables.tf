variable "alert_emails" {
  description = "Recipients for this account's topics (each must confirm the SNS subscription mail, one mail per region)."
  type        = list(string)
  default     = []
}

variable "central_event_bus_arn" {
  description = "Central bus in the security account. Null = network/shared-outputs.json."
  type        = string
  default     = null
}

variable "enable_us_east_1" {
  description = "Also deploy the us-east-1 instance (IAM, sign-in and Organizations events are delivered there only). Needs this account's tf-apply role in the region SCP's exempt list (live/_org alert_member_accounts)."
  type        = bool
  default     = true
}
