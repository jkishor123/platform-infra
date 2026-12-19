mock_provider "github" {}

variables {
  repository = "platform-infra"
  environments = {
    org     = { reviewer_team_ids = [1001] }
    tooling = { reviewer_team_ids = [1001] }
    nonprod = {}
    prod    = { reviewer_team_ids = [1001, 1002], wait_timer = 5 }
  }
}

run "default_branch_is_protected_with_no_bypass_and_required_reviews" {
  command = apply
  assert {
    condition     = github_repository_ruleset.default_branch.enforcement == "active" && github_repository_ruleset.default_branch.target == "branch" && one(one(github_repository_ruleset.default_branch.conditions).ref_name).include[0] == "~DEFAULT_BRANCH"
    error_message = "active branch ruleset on the default branch"
  }
  assert {
    condition     = length(github_repository_ruleset.default_branch.bypass_actors) == 0
    error_message = "no bypass actors: admins go through review as well"
  }
  assert {
    condition     = one(one(github_repository_ruleset.default_branch.rules).pull_request).require_code_owner_review && one(one(github_repository_ruleset.default_branch.rules).pull_request).require_last_push_approval && one(one(github_repository_ruleset.default_branch.rules).pull_request).required_approving_review_count == 1 && one(one(github_repository_ruleset.default_branch.rules).pull_request).dismiss_stale_reviews_on_push
    error_message = "CODEOWNERS review, last-push approval, stale reviews dismissed"
  }
  assert {
    condition     = one(one(github_repository_ruleset.default_branch.rules).required_status_checks).strict_required_status_checks_policy && one(one(one(github_repository_ruleset.default_branch.rules).required_status_checks).required_check).context == "checks"
    error_message = "the plan workflow's checks job is a required, up-to-date check"
  }
  assert {
    condition     = one(github_repository_ruleset.default_branch.rules).deletion && one(github_repository_ruleset.default_branch.rules).non_fast_forward && one(github_repository_ruleset.default_branch.rules).required_signatures
    error_message = "no deletes, no force pushes, signed commits"
  }
}

run "actions_are_restricted_and_the_default_token_is_read_only" {
  command = apply
  assert {
    condition     = github_actions_repository_permissions.this.allowed_actions == "selected" && one(github_actions_repository_permissions.this.allowed_actions_config).github_owned_allowed && !one(github_actions_repository_permissions.this.allowed_actions_config).verified_allowed
    error_message = "only GitHub-owned and explicitly listed actions run; 'verified creators' is not a trust boundary"
  }
  assert {
    condition     = toset(one(github_actions_repository_permissions.this.allowed_actions_config).patterns_allowed) == toset(["aws-actions/configure-aws-credentials@*", "hashicorp/setup-terraform@*", "terraform-linters/setup-tflint@*"])
    error_message = "allowlist matches the third-party actions the workflows use"
  }
  assert {
    condition     = github_workflow_repository_permissions.this.default_workflow_permissions == "read" && !github_workflow_repository_permissions.this.can_approve_pull_request_reviews
    error_message = "read-only default token; workflows cannot approve PRs"
  }
}

run "environments_gate_apply_and_only_main_may_deploy" {
  command = apply
  assert {
    condition     = toset(keys(github_repository_environment.this)) == toset(["org", "tooling", "nonprod", "prod"]) && toset(keys(github_repository_environment_deployment_policy.main_only)) == toset(["org", "tooling", "nonprod", "prod"])
    error_message = "the four environments the workflows and OIDC trust use, each limited to a branch policy"
  }
  assert {
    condition     = github_repository_environment_deployment_policy.main_only["prod"].branch_pattern == "main" && one(github_repository_environment.this["prod"].deployment_branch_policy).custom_branch_policies && !one(github_repository_environment.this["prod"].deployment_branch_policy).protected_branches
    error_message = "prod deploys only from main"
  }
  assert {
    condition     = github_repository_environment.this["prod"].prevent_self_review && github_repository_environment.this["org"].prevent_self_review && github_repository_environment.this["prod"].wait_timer == 5
    error_message = "the author cannot approve their own prod/org deployment"
  }
  assert {
    condition     = toset(one(github_repository_environment.this["prod"].reviewers).teams) == toset([1001, 1002])
    error_message = "prod requires the configured reviewer teams"
  }
}

run "repository_is_private_with_squash_only_merges_and_secret_scanning" {
  command = apply
  assert {
    condition     = github_repository.this.visibility == "private" && !github_repository.this.allow_merge_commit && !github_repository.this.allow_rebase_merge && github_repository.this.allow_squash_merge && github_repository.this.delete_branch_on_merge
    error_message = "private, squash only (linear history), branches deleted after merge"
  }
  assert {
    condition     = one(github_repository.this.security_and_analysis).secret_scanning[0].status == "enabled" && one(github_repository.this.security_and_analysis).secret_scanning_push_protection[0].status == "enabled" && github_repository_vulnerability_alerts.this.enabled
    error_message = "secret scanning, push protection and vulnerability alerts on"
  }
}

run "secret_scanning_can_be_declined_explicitly" {
  command = apply
  variables {
    secret_scanning = false
  }
  assert {
    condition     = length(github_repository.this.security_and_analysis) == 0
    error_message = "turning it off is an explicit input, not a silent default"
  }
}

run "rejects_public_visibility" {
  command = plan
  variables {
    visibility = "public"
  }
  expect_failures = [var.visibility]
}

run "prod_without_reviewers_is_rejected" {
  command = plan
  variables {
    environments = {
      org  = { reviewer_team_ids = [1001] }
      prod = {}
    }
  }
  expect_failures = [var.environments]
}

run "prod_must_prevent_self_review" {
  command = plan
  variables {
    environments = {
      org  = { reviewer_team_ids = [1001] }
      prod = { reviewer_team_ids = [1001], prevent_self_review = false }
    }
  }
  expect_failures = [var.environments]
}

run "org_environment_is_mandatory" {
  command = plan
  variables {
    environments = {
      prod = { reviewer_team_ids = [1001] }
    }
  }
  expect_failures = [var.environments]
}

run "rejects_a_bare_wildcard_action_pattern" {
  command = plan
  variables {
    allowed_action_patterns = ["*"]
  }
  expect_failures = [var.allowed_action_patterns]
}

run "rejects_empty_required_checks" {
  command = plan
  variables {
    required_status_checks = []
  }
  expect_failures = [var.required_status_checks]
}

run "required_check_is_bound_to_github_actions" {
  command = plan
  assert {
    condition     = alltrue([for r in one(one(github_repository_ruleset.default_branch.rules).required_status_checks).required_check : r.integration_id == 15368])
    error_message = "a status posted by another app must not satisfy the required check"
  }
}

run "tooling_environment_needs_reviewers_too" {
  command = plan
  variables {
    environments = {
      org     = { reviewer_team_ids = [1] }
      tooling = {}
      prod    = { reviewer_team_ids = [1] }
    }
  }
  expect_failures = [var.environments]
}
