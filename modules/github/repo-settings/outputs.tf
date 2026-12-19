output "repository" {
  value = github_repository.this.full_name
}

output "environments" {
  value = sort(keys(github_repository_environment.this))
}

output "ruleset_id" {
  value = github_repository_ruleset.default_branch.ruleset_id
}

output "environment_reviewer_teams" {
  description = "Required reviewer team ids per environment (empty list = no approval needed)."
  value       = { for k, e in github_repository_environment.this : k => flatten([for r in e.reviewers : r.teams]) }
}
