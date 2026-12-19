variable "repository" {
  description = "Repository name (without the org). The org comes from the provider owner."
  type        = string
  validation {
    condition     = can(regex("^[A-Za-z0-9._-]{1,100}$", var.repository))
    error_message = "a plain repository name."
  }
}

variable "visibility" {
  type    = string
  default = "private"
  validation {
    condition     = contains(["private", "internal"], var.visibility)
    error_message = "the platform repository is never public."
  }
}

variable "default_branch" {
  type    = string
  default = "main"
}

variable "required_status_checks" {
  description = "Job names that must pass before merge (the `checks` job of .github/workflows/plan.yml)."
  type        = list(string)
  default     = ["checks"]
  validation {
    condition     = length(var.required_status_checks) > 0
    error_message = "at least one required check, otherwise the branch protection gates nothing."
  }
}

variable "required_approvals" {
  type    = number
  default = 1
  validation {
    condition     = var.required_approvals >= 1 && var.required_approvals <= 6
    error_message = "1..6 approvals."
  }
}

variable "secret_scanning" {
  description = "Secret scanning and push protection. Free on public repos; on private repos it needs GitHub Advanced Security: set false only if the plan lacks it, and accept the gap."
  type        = bool
  default     = true
}

variable "allowed_action_patterns" {
  description = "Third-party actions allowed to run (GitHub-owned actions are always allowed). Everything else is blocked."
  type        = list(string)
  default = [
    "aws-actions/configure-aws-credentials@*",
    "hashicorp/setup-terraform@*",
    "terraform-linters/setup-tflint@*",
  ]
  validation {
    condition     = alltrue([for p in var.allowed_action_patterns : !startswith(p, "*") && strcontains(p, "/")])
    error_message = "patterns must name an owner/repo (no bare wildcard)."
  }
}

variable "environments" {
  description = "GitHub Environments used by the apply workflow (names are the env values from scripts/detect_stacks.py and the OIDC trust). Reviewers are numeric GitHub team or user ids."
  type = map(object({
    reviewer_team_ids   = optional(list(number), [])
    reviewer_user_ids   = optional(list(number), [])
    prevent_self_review = optional(bool, true)
    wait_timer          = optional(number, 0)
  }))
  validation {
    condition     = alltrue([for e in ["org", "tooling", "prod"] : contains(keys(var.environments), e)])
    error_message = "the org, tooling and prod environments must be managed here."
  }
  validation {
    condition     = alltrue([for e in ["org", "tooling", "prod"] : contains(keys(var.environments), e) && length(var.environments[e].reviewer_team_ids) + length(var.environments[e].reviewer_user_ids) > 0])
    error_message = "org, tooling and prod need at least one required reviewer: they change the organization, the state and production."
  }
  validation {
    condition     = alltrue([for e in ["org", "tooling", "prod"] : contains(keys(var.environments), e) && var.environments[e].prevent_self_review])
    error_message = "org, tooling and prod must prevent self-review."
  }
}
