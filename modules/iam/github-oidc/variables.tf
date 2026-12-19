variable "github_org" {
  description = "GitHub organization allowed to assume the roles."
  type        = string
  validation {
    condition     = can(regex("^[A-Za-z0-9-]{1,39}$", var.github_org))
    error_message = "github_org must be a plain GitHub org name (no wildcards)."
  }
}

variable "github_repo" {
  description = "GitHub repository (without org) allowed to assume the roles."
  type        = string
  validation {
    condition     = can(regex("^[A-Za-z0-9._-]{1,100}$", var.github_repo))
    error_message = "github_repo must be a plain repository name (no wildcards)."
  }
  validation {
    condition     = var.allow_placeholder_repo || "${var.github_org}/${var.github_repo}" != "ztask/platform-infra"
    error_message = "ztask/platform-infra is a local-only placeholder; set the real repo before using real AWS (allow_placeholder_repo is for emulator runs only)."
  }
}

variable "allow_placeholder_repo" {
  description = "Emulator-only escape hatch for the placeholder repo name. Must stay false for real AWS."
  type        = bool
  default     = false
}

variable "apply_environment" {
  description = "GitHub Environment that may assume tf-apply: org (management account), tooling (state/CI account), nonprod or prod."
  type        = string
  validation {
    condition     = contains(["org", "tooling", "nonprod", "prod"], var.apply_environment)
    error_message = "apply_environment must be one of: org, tooling, nonprod, prod."
  }
}

variable "create_oidc_provider" {
  description = "Create the GitHub OIDC provider in this account (only one per account is allowed)."
  type        = bool
  default     = true
}

variable "existing_oidc_provider_arn" {
  description = "ARN of an existing GitHub OIDC provider when create_oidc_provider = false."
  type        = string
  default     = ""
  validation {
    condition     = var.create_oidc_provider || length(var.existing_oidc_provider_arn) > 0
    error_message = "existing_oidc_provider_arn is required when create_oidc_provider is false."
  }
}

variable "state_bucket_arn" {
  description = "ARN of the state bucket for this account's trust zone."
  type        = string
}

variable "state_kms_key_arn" {
  description = "ARN of the KMS key encrypting that bucket."
  type        = string
}

variable "state_key_prefix" {
  description = "Only prefix these roles may touch in the bucket, e.g. accounts/123456789012/."
  type        = string
  validation {
    condition     = can(regex("^accounts/[0-9]{12}/$", var.state_key_prefix))
    error_message = "state_key_prefix must look like accounts/<12-digit-account-id>/ (no wildcards)."
  }
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "workload_role_path" {
  description = "IAM path under which tf-apply (and every role it creates) may create/change roles. Roles outside it (OrganizationAccountAccessRole, SSO roles, the CI roles) are untouchable by the pipeline."
  type        = string
  default     = "/workload/"
  validation {
    condition     = can(regex("^/[a-z0-9-]+/$", var.workload_role_path))
    error_message = "workload_role_path must look like /workload/."
  }
}

variable "protected_state_arns" {
  description = "State buckets, bucket/* and KMS key ARNs whose CONFIGURATION this account's pipeline must never change (boundary deny). Required for the tooling account."
  type        = list(string)
  default     = []
}

variable "denied_state_object_arns" {
  description = "State object ARNs (e.g. other zones' bucket/*) this account's apply role must never read or write, even though it is PowerUser."
  type        = list(string)
  default     = []
}

check "tooling_protects_state" {
  assert {
    condition     = var.apply_environment != "tooling" || length(var.protected_state_arns) > 0
    error_message = "The tooling account holds all state buckets: set protected_state_arns so its pipeline cannot tamper with them."
  }
}
