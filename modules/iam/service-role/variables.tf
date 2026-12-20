variable "team" {
  description = "Owning team (the folder name under live/<env>/<account>/). Part of the role name, the role path and the SSM path."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,28}[a-z0-9]$", var.team))
    error_message = "team must match ^[a-z][a-z0-9-]{1,28}[a-z0-9]$ (lower case, digits, hyphen)."
  }
  validation {
    condition     = !contains(["network", "baseline", "tooling", "security", "log-archive", "access", "shared", "platform", "admin", "root", "org", "aws", "ssm"], var.team)
    error_message = "team is a reserved name (platform layers and AWS-reserved prefixes cannot be team names)."
  }
}

variable "service" {
  description = "Service the role belongs to; second segment of the role name and of the SSM path."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,28}[a-z0-9]$", var.service))
    error_message = "service must match ^[a-z][a-z0-9-]{1,28}[a-z0-9]$."
  }
}

variable "environment" {
  description = "Environment of the account the stack is deployed to."
  type        = string

  validation {
    condition     = contains(["sandbox", "test", "staging", "prod"], var.environment)
    error_message = "environment must be one of sandbox, test, staging, prod."
  }
}

variable "owner" {
  description = "Accountable owner (a team alias or mailbox, no personal data). Becomes the `owner` tag."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9@._-]{1,62}$", var.owner))
    error_message = "owner must be 2-63 characters of a-z, 0-9, @ . _ - and start with a letter or digit."
  }
}

variable "name" {
  description = "Short purpose of the role (for example worker). Last part of the role name; also the resource segment of the SSM parameter names."
  type        = string
  default     = "role"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,20}[a-z0-9]$", var.name))
    error_message = "name must match ^[a-z][a-z0-9-]{0,20}[a-z0-9]$."
  }
}

variable "permissions_boundary_arn" {
  description = "REQUIRED. ARN of the permissions-boundary policy in THIS account (the platform's `tf-apply-boundary`, which the pipeline requires on every role it creates). There is no default and no way to create the role without one: the module refuses a null, empty, malformed or foreign-account value."
  type        = string

  validation {
    condition     = var.permissions_boundary_arn != null && can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:policy/([A-Za-z0-9+=,.@_-]+/)*[A-Za-z0-9+=,.@_-]+$", coalesce(var.permissions_boundary_arn, "x")))
    error_message = "permissions_boundary_arn is required and must be an IAM policy ARN (arn:aws:iam::<account>:policy/<name>)."
  }
}

variable "path_root" {
  description = "IAM path under which the pipeline may create roles (the `workload_role_path` of modules/iam/github-oidc). The role path is `<path_root>teams/<team>/`, so the pipeline's boundary lets it manage the role and nothing outside that path."
  type        = string
  default     = "/workload/"

  validation {
    condition     = can(regex("^/[a-z0-9-]+/$", var.path_root))
    error_message = "path_root must look like /workload/ (one lower-case segment)."
  }
}

variable "trusted_services" {
  description = "AWS service principals allowed to assume the role, for example [\"ecs-tasks.amazonaws.com\"] or [\"pods.eks.amazonaws.com\"] (EKS Pod Identity). Never accounts, users, wildcards or federated principals: cross-account and human access go through the platform's access layer. The trust statement is also pinned to this account with aws:SourceAccount."
  type        = list(string)

  validation {
    condition     = length(var.trusted_services) > 0 && length(var.trusted_services) <= 5
    error_message = "trusted_services needs 1 to 5 service principals."
  }
  validation {
    condition     = alltrue([for s in var.trusted_services : can(regex("^[a-z0-9-]+(\\.[a-z0-9-]+)*\\.amazonaws\\.com$", s))])
    error_message = "each trusted service must be a service principal such as lambda.amazonaws.com (no wildcards, accounts or ARNs)."
  }
  validation {
    condition     = !contains(var.trusted_services, "iam.amazonaws.com") && !contains(var.trusted_services, "sts.amazonaws.com") && !contains(var.trusted_services, "organizations.amazonaws.com")
    error_message = "iam, sts and organizations service principals cannot be trusted by a team role."
  }
}

variable "policy_statements" {
  description = "Allow statements of the role's single inline policy: list of { sid, actions, resources, conditions }. Guard rails (all enforced): actions must be `<service>:<Action>` (no bare `*`, no `*:*`), the iam, sts, organizations, account and kms-key-administration services are refused, and resources must be ARNs (no bare `*`). `conditions` is an optional list of { test, variable, values }. The permissions boundary caps whatever is listed here."
  type = list(object({
    sid       = string
    actions   = list(string)
    resources = list(string)
    conditions = optional(list(object({
      test     = string
      variable = string
      values   = list(string)
    })), [])
  }))
  default = []

  validation {
    condition     = alltrue([for s in var.policy_statements : can(regex("^[A-Za-z0-9]+$", s.sid))])
    error_message = "each statement sid must be alphanumeric."
  }
  validation {
    condition     = alltrue([for s in var.policy_statements : length(s.actions) > 0 && length(s.resources) > 0])
    error_message = "each statement needs at least one action and one resource."
  }
  validation {
    condition     = alltrue(flatten([for s in var.policy_statements : [for a in s.actions : can(regex("^[a-z0-9-]+:[A-Za-z0-9*]+$", a))]]))
    error_message = "actions must look like service:Action (a bare * is not allowed)."
  }
  validation {
    condition     = alltrue(flatten([for s in var.policy_statements : [for a in s.actions : !can(regex("^(iam|sts|organizations|account|sso|sso-directory|identitystore):", lower(a))) && !can(regex("^\\*", a))]]))
    error_message = "iam:, sts:, organizations:, account:, sso: and identitystore: actions (and actions starting with *) cannot be granted by a team role."
  }
  validation {
    condition     = alltrue(flatten([for s in var.policy_statements : [for a in s.actions : !startswith(lower(a), "kms:") || can(regex("^kms:(encrypt|decrypt|generatedatakey|generatedatakeywithoutplaintext|generatedatakeypair|generatedatakeypairwithoutplaintext|reencryptfrom|reencryptto|describekey)$", lower(a)))]]))
    error_message = "kms key administration actions cannot be granted by a team role (use, not manage, keys)."
  }
  validation {
    condition     = alltrue(flatten([for s in var.policy_statements : [for r in s.resources : startswith(r, "arn:")]]))
    error_message = "resources must be ARNs (a bare * is not allowed); scope them to the team's own resources."
  }
}

variable "max_session_duration" {
  description = "Maximum session duration in seconds (1 to 12 hours)."
  type        = number
  default     = 3600

  validation {
    condition     = var.max_session_duration >= 3600 && var.max_session_duration <= 43200
    error_message = "max_session_duration must be between 3600 and 43200."
  }
}

variable "publish_to_ssm" {
  description = "Publish the role ARN and name (identifiers, never secrets) to SSM Parameter Store under /<team>/<service>/<environment>/<name>/<attribute>."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Extra tags. The module always sets team, service, env, owner and managed-by, and those cannot be overridden."
  type        = map(string)
  default     = {}
}
