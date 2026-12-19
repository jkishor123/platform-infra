variable "groups" {
  description = "Directory groups to create (name -> description). Membership is managed in the directory, not here."
  type        = map(string)
  validation {
    condition     = alltrue([for g in keys(var.groups) : can(regex("^[a-z][a-z0-9-]{1,62}$", g))])
    error_message = "group names: lowercase letters, digits, hyphens."
  }
}

variable "permission_sets" {
  description = "Permission sets. admin = true marks an administrator-class set (extra guards apply)."
  type = map(object({
    description         = string
    session_duration    = string
    managed_policy_arns = list(string)
    inline_policy       = optional(string)
    admin               = optional(bool, false)
  }))
  validation {
    condition     = alltrue([for n, p in var.permission_sets : can(regex("^PT([1-9]|1[0-2])H$", p.session_duration))])
    error_message = "session_duration must be PT1H..PT12H (Identity Center minimum is 1 hour)."
  }
  validation {
    condition     = alltrue([for n, p in var.permission_sets : !p.admin || contains(["PT1H", "PT2H"], p.session_duration)])
    error_message = "administrator-class sets must have a session of at most 2 hours."
  }
  validation {
    condition     = alltrue([for n, p in var.permission_sets : alltrue([for a in p.managed_policy_arns : can(regex("^arn:aws:iam::aws:policy/", a))])])
    error_message = "managed policies must be AWS-managed policy ARNs."
  }
  validation {
    condition     = alltrue([for n, p in var.permission_sets : p.inline_policy == null || can(jsondecode(p.inline_policy))])
    error_message = "inline_policy must be valid JSON."
  }
  validation {
    condition     = alltrue([for n, p in var.permission_sets : length(p.managed_policy_arns) > 0 || p.inline_policy != null])
    error_message = "a permission set with no policy grants nothing; remove it or give it a policy."
  }
}

variable "assignments" {
  description = "Group -> permission set -> account ids."
  type = list(object({
    group          = string
    permission_set = string
    accounts       = list(string)
  }))
  validation {
    condition     = alltrue([for a in var.assignments : length(a.accounts) > 0 && alltrue([for id in a.accounts : can(regex("^[0-9]{12}$", id))])])
    error_message = "each assignment needs at least one 12-digit account id."
  }
  validation {
    condition     = alltrue([for a in var.assignments : contains(keys(var.groups), a.group)])
    error_message = "an assignment references a group that is not defined in `groups`."
  }
  validation {
    condition     = alltrue([for a in var.assignments : contains(keys(var.permission_sets), a.permission_set)])
    error_message = "an assignment references a permission set that is not defined in `permission_sets`."
  }
  # Prod is an ALLOWLIST, not a "this set is marked admin" check: a new set (or PowerUserAccess) cannot reach prod unless it is
  # explicitly allowed, and only prod_admin_groups (break-glass) may hold anything else there.
  validation {
    condition = alltrue(flatten([for a in var.assignments : [
      for id in a.accounts : contains(var.prod_allowed_permission_sets, a.permission_set) || contains(var.prod_admin_groups, a.group)
      if contains(var.prod_account_ids, id)
    ]]))
    error_message = "a prod account is assigned a permission set outside prod_allowed_permission_sets through a group that is not in prod_admin_groups. Prod write/admin access is break-glass or a reviewed, time-boxed exception."
  }
}

variable "prod_account_ids" {
  description = "Account ids in the prod OU. Required and non-empty: an empty list would silently switch the prod guard off."
  type        = list(string)
  validation {
    condition     = length(var.prod_account_ids) > 0 && alltrue([for id in var.prod_account_ids : can(regex("^[0-9]{12}$", id))])
    error_message = "prod_account_ids must contain at least one 12-digit account id."
  }
}

variable "prod_allowed_permission_sets" {
  description = "Permission sets any group may hold in a prod account. Everything else needs a group in prod_admin_groups."
  type        = list(string)
  default     = ["ReadOnly", "SecurityAudit"]
}

variable "prod_admin_groups" {
  description = "Groups allowed to hold any permission set in prod (break-glass)."
  type        = list(string)
  default     = ["break-glass"]
}
