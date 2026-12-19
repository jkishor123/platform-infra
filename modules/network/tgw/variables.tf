variable "name" {
  type    = string
  default = "ztask"
}

variable "amazon_side_asn" {
  description = "Private ASN for the TGW. Must not clash with any on-prem BGP ASN you attach later."
  type        = number
  default     = 64512
  validation {
    condition     = var.amazon_side_asn >= 64512 && var.amazon_side_asn <= 65534
    error_message = "use a private 16-bit ASN (64512-65534)."
  }
}

variable "share_with_principals" {
  description = "Who may attach VPCs: the organization ARN (arn:aws:organizations::<mgmt>:organization/o-...), OU ARNs, or account ids. Never empty: an unshared TGW cannot connect any other account's VPC. External (non-org) principals are not allowed."
  type        = list(string)
  validation {
    condition     = length(var.share_with_principals) > 0
    error_message = "share the TGW with at least the organization."
  }
  validation {
    condition     = alltrue([for p in var.share_with_principals : can(regex("^(arn:aws:organizations::[0-9]{12}:(organization/o-[a-z0-9]+|ou/o-[a-z0-9]+/ou-[a-z0-9-]+)|[0-9]{12})$", p))])
    error_message = "principals must be an organization ARN, an OU ARN or a 12-digit account id."
  }
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "ram_share_enabled" {
  description = "Create the RAM share of the TGW. Leave true: without it no other account can attach a VPC. The switch exists only because Moto cannot read RAM shares (ListResourceSharePermissions)."
  type        = bool
  default     = true
}

variable "flow_log_bucket_arn" {
  description = "Audit archive bucket ARN. TGW flow logs show hub-level flows (who talks to whom across VPCs) that per-VPC flow logs cannot."
  type        = string
  validation {
    condition     = can(regex("^arn:aws:s3:::[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.flow_log_bucket_arn))
    error_message = "must be an S3 bucket ARN (no object path)."
  }
}

variable "route_table_environments" {
  description = "One TGW route table per environment. Attachments only see attachments of the same environment."
  type        = list(string)
  default     = ["prod", "non-prod"]
  validation {
    condition     = length(var.route_table_environments) > 0 && length(distinct(var.route_table_environments)) == length(var.route_table_environments)
    error_message = "at least one, no duplicates."
  }
}

variable "attachments" {
  description = "VPC attachments to place in a route table: name -> { attachment_id, environment }. Empty until the spokes have attached. The environment decides who this VPC can reach (its own environment only)."
  type = map(object({
    attachment_id = string
    environment   = string
  }))
  default = {}
  validation {
    condition     = alltrue([for k, a in var.attachments : can(regex("^tgw-attach-[0-9a-f]{8,17}$", a.attachment_id))])
    error_message = "attachment_id must look like tgw-attach-0123456789abcdef0."
  }
  validation {
    condition     = alltrue([for k, a in var.attachments : contains(var.route_table_environments, a.environment)])
    error_message = "an attachment names an environment that has no route table (route_table_environments)."
  }
}
