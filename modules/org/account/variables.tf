variable "name" {
  description = "Account name, <env>-<workload>, e.g. prod-core. Treat as immutable."
  type        = string
  validation {
    condition     = can(regex("^[a-z0-9-]{3,40}$", var.name))
    error_message = "name must match ^[a-z0-9-]{3,40}$."
  }
}

variable "email" {
  description = "Unique root-user email. Must be a monitored shared alias, never a personal mailbox."
  type        = string
  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.email))
    error_message = "email must be a valid email address."
  }
}

variable "environment" {
  description = "Environment; selects the parent OU. Unknown values fail (fail-closed)."
  type        = string
  validation {
    condition     = contains(keys(var.env_to_ou_id), var.environment)
    error_message = "environment must be one of the keys of env_to_ou_id (no default OU; see ADR 0003)."
  }
}

variable "env_to_ou_id" {
  description = "Map environment -> parent id, from module org/ou output env_to_ou_id."
  type        = map(string)
}

variable "owner" {
  description = "Owning team/contact. Required."
  type        = string
  validation {
    condition     = length(trimspace(var.owner)) > 0
    error_message = "owner must not be empty."
  }
}

variable "cost_center" {
  description = "Cost center for chargeback. Required."
  type        = string
  validation {
    condition     = length(trimspace(var.cost_center)) > 0
    error_message = "cost_center must not be empty."
  }
}

variable "pci_scope" {
  description = "True if the account is in PCI scope (drives account-level SCPs in a later phase)."
  type        = bool
  default     = false
}

variable "role_name" {
  description = "Name of the admin role AWS creates in the new account (trusts the management account)."
  type        = string
  default     = "OrganizationAccountAccessRole"
}

variable "tags" {
  description = "Extra tags."
  type        = map(string)
  default     = {}
}
