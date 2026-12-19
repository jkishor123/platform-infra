variable "name" {
  description = "VPC name prefix, e.g. prod-core or staging."
  type        = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,30}$", var.name))
    error_message = "lowercase letters, digits, hyphens; 2-31 chars."
  }
}

variable "cidr_block" {
  description = "The VPC /16, allocated in network/cidr-registry.json (never invent one here)."
  type        = string
  validation {
    condition     = can(cidrhost(var.cidr_block, 0)) && endswith(var.cidr_block, "/16") && startswith(var.cidr_block, "10.")
    error_message = "must be a /16 inside 10.0.0.0/8."
  }
}

variable "az_names" {
  description = "Exactly three distinct availability zones (ADR 0009: every VPC is 3-AZ with one NAT per AZ)."
  type        = list(string)
  validation {
    condition     = length(var.az_names) == 3 && length(distinct(var.az_names)) == 3
    error_message = "provide exactly 3 distinct availability zones."
  }
}

variable "flow_log_bucket_arn" {
  description = "ARN of the central audit archive bucket (live/shared/log-archive/archive). Flow logs are mandatory."
  type        = string
  validation {
    condition     = can(regex("^arn:aws:s3:::[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.flow_log_bucket_arn))
    error_message = "must be an S3 bucket ARN (no object path)."
  }
}

variable "transit_gateway_id" {
  description = "The shared hub TGW (output of live/shared/network/tgw). Every VPC attaches to it."
  type        = string
  validation {
    condition     = can(regex("^tgw-[0-9a-f]{8,17}$", var.transit_gateway_id))
    error_message = "must be a transit gateway id (tgw-...)."
  }
}

variable "tgw_destination_cidrs" {
  description = "Prefixes routed to the TGW from every route table. The default 10.0.0.0/8 covers the whole registry; it is less specific than each VPC's own /16, so local traffic stays local."
  type        = list(string)
  default     = ["10.0.0.0/8"]
  validation {
    condition     = length(var.tgw_destination_cidrs) > 0 && alltrue([for c in var.tgw_destination_cidrs : can(cidrnetmask(c)) && c != "0.0.0.0/0"])
    error_message = "valid IPv4 CIDRs, never 0.0.0.0/0 (the internet default route goes to the NAT/IGW, not the TGW)."
  }
}

variable "interface_endpoints" {
  description = "Interface endpoint services to create in the private subnets, e.g. [\"ssm\", \"ecr.api\", \"ecr.dkr\", \"logs\"]. Each costs per AZ per hour: add only what is used."
  type        = list(string)
  default     = []
}

variable "gateway_endpoint_policy" {
  description = "Optional JSON endpoint policy for the S3/DynamoDB gateway endpoints (null = AWS default allow-all). Use it to stop exfiltration to buckets outside the organization."
  type        = string
  default     = null
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "data_tier_mesh_access" {
  description = "Allow the data subnets to talk to OTHER VPCs over the TGW. Off by default: the data-tier NACL then blocks 10.0.0.0/8 outside this VPC in both directions, so sandbox cannot reach prod data subnets even though the route exists."
  type        = bool
  default     = false
}
