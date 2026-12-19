variable "root_id" {
  description = "ID of the organization root (r-xxxx) that parents the OUs."
  type        = string
}

variable "environments" {
  description = "Map of environment name -> OU name. Only the OUs 'prod' and 'non-prod' are allowed."
  type        = map(string)

  validation {
    condition     = alltrue([for ou in values(var.environments) : contains(["prod", "non-prod"], ou)])
    error_message = "OU names must be 'prod' or 'non-prod' (exactly two OUs are allowed; see ADR 0003)."
  }

  validation {
    condition     = toset(values(var.environments)) == toset(["prod", "non-prod"])
    error_message = "Exactly the two OUs 'prod' and 'non-prod' must be used (each needs at least one environment)."
  }

  validation {
    condition     = !contains(keys(var.environments), "shared")
    error_message = "'shared' is a reserved environment name (maps to the org root)."
  }

  validation {
    condition     = alltrue([for env in keys(var.environments) : can(regex("^[a-z0-9-]{2,30}$", env))])
    error_message = "Environment names must match ^[a-z0-9-]{2,30}$."
  }
}

variable "shared_at_root" {
  description = "Map environment 'shared' to the org root so shared accounts (log-archive, tooling) sit outside both OUs."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Extra tags for the OUs."
  type        = map(string)
  default     = {}
}
