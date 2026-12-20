variable "name" {
  description = "Security group name prefix (Terraform appends a unique suffix so a replacement can be created before the old group is destroyed)."
  type        = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,40}[a-z0-9]$", var.name))
    error_message = "name must match ^[a-z][a-z0-9-]{1,40}[a-z0-9]$ (lower case, digits, hyphen)."
  }
}

variable "vpc_id" {
  description = "VPC the group belongs to (output of modules/network/vpc)."
  type        = string
  validation {
    condition     = can(regex("^vpc-[0-9a-f]{8,17}$", var.vpc_id))
    error_message = "vpc_id must look like vpc-0123456789abcdef0."
  }
}

variable "description" {
  description = "What the group protects. Shown in the console; required so a group is never anonymous."
  type        = string
  validation {
    condition     = length(trimspace(var.description)) >= 5 && length(var.description) <= 255 && can(regex("^[A-Za-z0-9 ._:/=+@()#,;-]+$", var.description))
    error_message = "description must be 5-255 characters of the set EC2 accepts (letters, digits, space and ._:/=+@()#,;-)."
  }
}

variable "owner" {
  description = "Accountable owner (a team alias or mailbox, no personal data). Becomes the `owner` tag used by cost allocation and the tag policy."
  type        = string
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9@._-]{1,62}$", var.owner))
    error_message = "owner must be 2-63 characters of a-z, 0-9, @ . _ - and start with a letter or digit."
  }
}

variable "cost_center" {
  description = "Cost center, becomes the `cost-center` tag (same key the account module sets)."
  type        = string
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,40}$", var.cost_center))
    error_message = "cost_center must be 2-41 characters of a-z, 0-9, hyphen."
  }
}

variable "environment" {
  description = "Environment of the account, becomes the `env` tag."
  type        = string
  validation {
    condition     = contains(["sandbox", "test", "staging", "prod"], var.environment)
    error_message = "environment must be one of sandbox, test, staging, prod."
  }
}

variable "pci_scope" {
  description = "True when the workload is in the cardholder data environment (`pci-scope` tag). Then every ingress CIDR must be private address space (RFC 1918): nothing reaches the CDE directly from a public range."
  type        = bool
  default     = false
}

variable "ingress_rules" {
  description = <<-EOT
    Allowed inbound traffic, keyed by a short rule name. Nothing is allowed by default. Each rule needs a description, tcp or udp,
    a port range (never the whole range, never SSH 22 or RDP 3389: use SSM Session Manager) and at least one source among
    `cidrs` (IPv4, never wider than /8, never 0.0.0.0/0), `security_group_ids`, `prefix_list_ids`.
  EOT
  type = map(object({
    description        = string
    protocol           = optional(string, "tcp")
    from_port          = number
    to_port            = number
    cidrs              = optional(list(string), [])
    security_group_ids = optional(list(string), [])
    prefix_list_ids    = optional(list(string), [])
  }))
  default = {}

  validation {
    condition     = alltrue([for r in values(var.ingress_rules) : length(trimspace(r.description)) >= 3])
    error_message = "every ingress rule needs a description (what is allowed and why)."
  }
  validation {
    condition     = alltrue([for r in values(var.ingress_rules) : contains(["tcp", "udp"], r.protocol)])
    error_message = "protocol must be tcp or udp (no -1 / all protocols, no icmp)."
  }
  validation {
    condition     = alltrue([for r in values(var.ingress_rules) : r.from_port >= 1 && r.to_port <= 65535 && r.from_port <= r.to_port])
    error_message = "ports must satisfy 1 <= from_port <= to_port <= 65535."
  }
  validation {
    condition     = alltrue([for r in values(var.ingress_rules) : !(r.from_port <= 1 && r.to_port >= 65535)])
    error_message = "a rule must not open the whole port range."
  }
  validation {
    condition     = alltrue([for r in values(var.ingress_rules) : !(r.from_port <= 22 && r.to_port >= 22) && !(r.from_port <= 3389 && r.to_port >= 3389)])
    error_message = "no SSH (22) or RDP (3389) ingress, not even inside a wider range: use SSM Session Manager."
  }
  validation {
    condition     = alltrue([for r in values(var.ingress_rules) : length(r.cidrs) + length(r.security_group_ids) + length(r.prefix_list_ids) > 0])
    error_message = "every ingress rule needs a source (cidrs, security_group_ids or prefix_list_ids)."
  }
  validation {
    condition     = alltrue(flatten([for r in values(var.ingress_rules) : [for c in r.cidrs : can(regex("^[0-9]{1,3}(\\.[0-9]{1,3}){3}/[0-9]{1,2}$", c)) && can(cidrhost(c, 0)) && try(tonumber(split("/", c)[1]) >= 8, false)]]))
    error_message = "ingress cidrs must be valid IPv4 CIDRs no wider than /8: 0.0.0.0/0 (the internet) and other very wide ranges are refused."
  }
  validation {
    condition     = alltrue(flatten([for r in values(var.ingress_rules) : [for s in r.security_group_ids : can(regex("^sg-[0-9a-f]{8,17}$", s))]]))
    error_message = "security_group_ids must look like sg-0123456789abcdef0."
  }
  validation {
    condition     = alltrue(flatten([for r in values(var.ingress_rules) : [for s in r.prefix_list_ids : can(regex("^pl-[0-9a-f]{8,17}$", s))]]))
    error_message = "prefix_list_ids must look like pl-0123456789abcdef0."
  }
}

variable "egress_rules" {
  description = <<-EOT
    Allowed outbound traffic, same shape and same restrictions as `ingress_rules` (destinations in `cidrs`, `security_group_ids`,
    `prefix_list_ids`). Default: NONE, the group blocks all outbound traffic, so a workload must name every dependency (a VPC endpoint
    prefix list, a database security group, an explicit partner CIDR). There is deliberately no "allow all outbound" switch.
  EOT
  type = map(object({
    description        = string
    protocol           = optional(string, "tcp")
    from_port          = number
    to_port            = number
    cidrs              = optional(list(string), [])
    security_group_ids = optional(list(string), [])
    prefix_list_ids    = optional(list(string), [])
  }))
  default = {}

  validation {
    condition     = alltrue([for r in values(var.egress_rules) : length(trimspace(r.description)) >= 3])
    error_message = "every egress rule needs a description (what is allowed and why)."
  }
  validation {
    condition     = alltrue([for r in values(var.egress_rules) : contains(["tcp", "udp"], r.protocol)])
    error_message = "protocol must be tcp or udp (no -1 / all protocols, no icmp)."
  }
  validation {
    condition     = alltrue([for r in values(var.egress_rules) : r.from_port >= 1 && r.to_port <= 65535 && r.from_port <= r.to_port])
    error_message = "ports must satisfy 1 <= from_port <= to_port <= 65535."
  }
  validation {
    condition     = alltrue([for r in values(var.egress_rules) : !(r.from_port <= 1 && r.to_port >= 65535)])
    error_message = "a rule must not open the whole port range."
  }
  validation {
    condition     = alltrue([for r in values(var.egress_rules) : length(r.cidrs) + length(r.security_group_ids) + length(r.prefix_list_ids) > 0])
    error_message = "every egress rule needs a destination (cidrs, security_group_ids or prefix_list_ids)."
  }
  validation {
    condition     = alltrue(flatten([for r in values(var.egress_rules) : [for c in r.cidrs : can(regex("^[0-9]{1,3}(\\.[0-9]{1,3}){3}/[0-9]{1,2}$", c)) && can(cidrhost(c, 0)) && try(tonumber(split("/", c)[1]) >= 8, false)]]))
    error_message = "egress cidrs must be valid IPv4 CIDRs no wider than /8: 0.0.0.0/0 (open egress) and other very wide ranges are refused."
  }
  validation {
    condition     = alltrue(flatten([for r in values(var.egress_rules) : [for s in r.security_group_ids : can(regex("^sg-[0-9a-f]{8,17}$", s))]]))
    error_message = "security_group_ids must look like sg-0123456789abcdef0."
  }
  validation {
    condition     = alltrue(flatten([for r in values(var.egress_rules) : [for s in r.prefix_list_ids : can(regex("^pl-[0-9a-f]{8,17}$", s))]]))
    error_message = "prefix_list_ids must look like pl-0123456789abcdef0."
  }
}

variable "tags" {
  description = "Extra tags. The required tags (owner, cost-center, env, pci-scope, managed-by) always win over these."
  type        = map(string)
  default     = {}
}
