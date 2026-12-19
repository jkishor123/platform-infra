variable "flow_log_bucket_arn" {
  description = "Audit archive bucket ARN. Null = network/shared-outputs.json."
  type        = string
  default     = null
}

variable "transit_gateway_id" {
  description = "Hub TGW (shared through RAM). Null = network/shared-outputs.json."
  type        = string
  default     = null
}

variable "az_names" {
  description = "Exactly three AZs, pinned on purpose (a data-source lookup could shift subnets when AWS adds a zone)."
  type        = list(string)
  default     = ["eu-central-1a", "eu-central-1b", "eu-central-1c"]
}

variable "interface_endpoints" {
  description = "Interface endpoints for private access to AWS APIs. Each costs per AZ per hour; trim per environment if needed."
  type        = list(string)
  default     = ["logs", "kms", "sts", "ssm", "ssmmessages", "ec2messages"]
}
