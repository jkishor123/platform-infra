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
