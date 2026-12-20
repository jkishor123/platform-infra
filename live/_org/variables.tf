variable "environments" {
  description = "Environment -> OU name. Exactly the OUs prod and non-prod (enforced by the ou module)."
  type        = map(string)
  default = {
    prod    = "prod"
    staging = "non-prod"
    sandbox = "non-prod"
    test    = "non-prod"
  }
}

variable "accounts" {
  description = "Accounts to create, keyed by account name (treat keys as immutable)."
  type = map(object({
    email       = string
    environment = string
    owner       = string
    cost_center = string
    pci_scope   = optional(bool, false)
    tags        = optional(map(string), {})
  }))

  validation {
    condition     = length(distinct([for a in values(var.accounts) : lower(a.email)])) == length(var.accounts)
    error_message = "Every account needs a unique root email."
  }

  validation {
    condition     = alltrue([for a in values(var.accounts) : anytrue([for d in var.allowed_email_domains : endswith(lower(a.email), "@${lower(d)}")])])
    error_message = "Root emails must belong to allowed_email_domains. Accounts cannot be closed by Terraform, so a wrong root email is hard to undo."
  }

  validation {
    condition     = alltrue([for n, a in var.accounts : a.environment != "shared" || contains(var.shared_account_names, n)])
    error_message = "environment 'shared' (org root, outside both OUs) is only allowed for names in shared_account_names."
  }

  validation {
    condition     = alltrue([for n, a in var.accounts : !a.pci_scope || a.environment == "prod"])
    error_message = "pci_scope=true requires environment 'prod'."
  }
}

variable "shared_account_names" {
  description = "Explicit allow-list of accounts that may sit at the org root (environment = shared). Changing it needs security review."
  type        = set(string)
  default     = ["shared-tooling", "shared-log-archive", "shared-security", "shared-network"]
}

variable "allowed_email_domains" {
  description = "Domains root-user emails must belong to (use monitored shared aliases, e.g. aws+prod-core@ztask.com)."
  type        = set(string)
  default     = ["ztask.com"]
}

variable "enabled_policy_types" {
  description = "Organization policy types. Mirror the existing organization's list before the first apply (docs/runbooks/org-import.md): a type missing here is DISABLED."
  type        = list(string)
  default     = ["SERVICE_CONTROL_POLICY", "TAG_POLICY"]
  validation {
    condition     = contains(var.enabled_policy_types, "SERVICE_CONTROL_POLICY")
    error_message = "SERVICE_CONTROL_POLICY must stay enabled (the SCPs depend on it)."
  }
}

variable "service_access_principals" {
  description = "AWS services allowed to operate organization-wide. Managed here (ADR 0007); mirror an existing org's values before the first apply."
  type        = list(string)
  default = [
    "cloudtrail.amazonaws.com", "config.amazonaws.com", "config-multiaccountsetup.amazonaws.com",
    "guardduty.amazonaws.com", "securityhub.amazonaws.com", "access-analyzer.amazonaws.com",
    "sso.amazonaws.com", "iam.amazonaws.com", "ram.amazonaws.com",
  ]
}

variable "delegated_admin_account" {
  description = "Account that administers the security services (ADR 0007)."
  type        = string
  default     = "shared-security"
}

variable "delegate_securityhub" {
  description = "Register the Security Hub organization admin. Emulators cannot do this (docs/spike/SUMMARY.md): false only for local runs."
  type        = bool
  default     = true
}

variable "scp_canary_account" {
  description = "Account that receives SCPs first (ADR 0006)."
  type        = string
  default     = "sandbox"
}

variable "scp_stage" {
  description = "Rollout stage per SCP: off | canary (canary account only) | nonprod (canary + non-prod OU for root-scoped SCPs) | full (final target). At most 4 custom SCPs may sit on one target."
  type        = map(string)
  default = {
    "guardrails-core"    = "canary"
    "region-restriction" = "canary"
    "security-floor"     = "canary"
    "prod-hardening"     = "off"
    "nonprod-cost"       = "off"
    "pci-cde"            = "off"
  }
  validation {
    condition     = alltrue([for k, s in var.scp_stage : contains(["off", "canary", "nonprod", "full"], s)])
    error_message = "stage must be one of off, canary, nonprod, full."
  }
  validation {
    # The canary account receives every policy that is still staged (canary/nonprod). AWS allows 5 per target incl. FullAWSAccess.
    condition     = length([for k, s in var.scp_stage : k if contains(["canary", "nonprod"], s)]) <= 4
    error_message = "At most 4 SCPs may be in the canary/nonprod stage at once (5 per target including FullAWSAccess): promote some to 'full' first."
  }
  validation {
    condition     = toset(keys(var.scp_stage)) == toset(["guardrails-core", "region-restriction", "security-floor", "prod-hardening", "nonprod-cost", "pci-cde"])
    error_message = "scp_stage must have exactly one entry per SCP in the catalog (a missing or misspelt key must not silently leave a policy off)."
  }
}

variable "org_delegated_principals" {
  description = "Services registered through the Organizations delegated-admin API. GuardDuty and Security Hub use their own APIs (delegation.tf). Moto knows only some principals: local/run-org.sh narrows this list; real runs keep the default."
  type        = list(string)
  default     = ["cloudtrail.amazonaws.com", "config.amazonaws.com", "config-multiaccountsetup.amazonaws.com", "access-analyzer.amazonaws.com"]
}

variable "enable_ram_org_sharing" {
  description = "Let RAM share resources (the hub Transit Gateway) with the whole organization. Needed by ADR 0009; false only for emulator runs that cannot do it."
  type        = bool
  default     = true
}

variable "root_access_management_enabled" {
  description = "Enable centralized root access management (removes the need for member-account root credentials). Keep true. False only for emulators that lack the API."
  type        = bool
  default     = true
}

variable "alert_member_accounts" {
  description = "Member accounts that run a security-alerts stack (live/<env>/<account>/alerts). Their tf-apply role is exempt from the region SCP so it can maintain the us-east-1 rules (IAM and sign-in events exist only there)."
  type        = list(string)
  default     = ["sandbox"]
  validation {
    condition     = alltrue([for a in var.alert_member_accounts : can(regex("^[a-z0-9-]+$", a))])
    error_message = "account names as keyed in accounts.auto.tfvars."
  }
}
