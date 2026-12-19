variable "github_org" {
  description = "GitHub organization. Required (no default, so a forgotten value cannot hit another org). 'ztask' is a LOCAL-ONLY placeholder."
  type        = string
}

variable "repository" {
  type    = string
  default = "platform-infra"
}

variable "reviewer_team_ids" {
  description = "Numeric GitHub team ids that must approve org, tooling and prod deployments. Required: the repository cannot know them. Look up with `gh api orgs/<org>/teams/<slug> --jq .id`."
  type        = list(number)
  validation {
    condition     = length(var.reviewer_team_ids) > 0
    error_message = "Set reviewer_team_ids (platform + security teams): org and prod deployments need reviewers."
  }
}
