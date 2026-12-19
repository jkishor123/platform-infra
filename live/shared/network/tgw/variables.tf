variable "share_with_principals" {
  description = "Principals the TGW is shared with. Null = [organization_arn] from network/shared-outputs.json."
  type        = list(string)
  default     = null
}

variable "flow_log_bucket_arn" {
  description = "Audit archive bucket ARN. Null = network/shared-outputs.json."
  type        = string
  default     = null
}

variable "ram_share_enabled" {
  description = "Keep true. False only for emulator runs."
  type        = bool
  default     = true
}

variable "attachments" {
  description = "VPC name -> TGW attachment id (output tgw_attachment_id of each VPC stack). Null = tgw_attachments in network/shared-outputs.json. Empty until the spokes have attached; the hub then associates each with its environment's route table."
  type        = map(string)
  default     = null
}
