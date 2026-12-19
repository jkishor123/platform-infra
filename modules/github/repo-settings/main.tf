# Repository settings as code (ADR 0011): merge policy, branch ruleset, Actions restrictions, and the Environments that gate `apply`.
# Credentials come from the provider (GitHub App installation or GITHUB_TOKEN in the environment); nothing secret is declared here.

resource "github_repository" "this" {
  #checkov:skip=CKV_GIT_3: vulnerability alerts are enabled by github_repository_vulnerability_alerts below; the inline argument is deprecated in provider 6.x
  name       = var.repository
  visibility = var.visibility

  has_issues             = true
  delete_branch_on_merge = true
  allow_squash_merge     = true
  allow_merge_commit     = false
  allow_rebase_merge     = false
  allow_auto_merge       = false

  dynamic "security_and_analysis" {
    for_each = var.secret_scanning ? [1] : []
    content {
      secret_scanning {
        status = "enabled"
      }
      secret_scanning_push_protection {
        status = "enabled"
      }
    }
  }

  # The repository holds the whole platform: never delete it through Terraform.
  lifecycle {
    prevent_destroy = true
  }
}

resource "github_repository_vulnerability_alerts" "this" {
  repository = github_repository.this.name
  enabled    = true
}

# One ruleset on the default branch, no bypass actors: even admins go through a reviewed PR with passing checks.
resource "github_repository_ruleset" "default_branch" {
  name        = "protect-${var.default_branch}"
  repository  = github_repository.this.name
  target      = "branch"
  enforcement = "active"

  conditions {
    ref_name {
      include = ["~DEFAULT_BRANCH"]
      exclude = []
    }
  }

  rules {
    deletion                = true
    non_fast_forward        = true
    required_linear_history = true
    required_signatures     = true

    pull_request {
      required_approving_review_count   = var.required_approvals
      dismiss_stale_reviews_on_push     = true
      require_code_owner_review         = true
      require_last_push_approval        = true
      required_review_thread_resolution = true
    }

    required_status_checks {
      strict_required_status_checks_policy = true
      dynamic "required_check" {
        for_each = toset(var.required_status_checks)
        content {
          context        = required_check.value
          integration_id = 15368 # GitHub Actions: a status posted by any other app or the status API does not satisfy the check
        }
      }
    }
  }
}

resource "github_actions_repository_permissions" "this" {
  repository      = github_repository.this.name
  enabled         = true
  allowed_actions = "selected"

  allowed_actions_config {
    github_owned_allowed = true
    verified_allowed     = false
    patterns_allowed     = var.allowed_action_patterns
  }
}

# Workflows get a read-only token by default and cannot approve their own pull requests; jobs request more explicitly.
resource "github_workflow_repository_permissions" "this" {
  repository                       = github_repository.this.name
  default_workflow_permissions     = "read"
  can_approve_pull_request_reviews = false
}

resource "github_repository_environment" "this" {
  for_each            = var.environments
  repository          = github_repository.this.name
  environment         = each.key
  prevent_self_review = each.value.prevent_self_review
  wait_timer          = each.value.wait_timer

  dynamic "reviewers" {
    for_each = length(each.value.reviewer_team_ids) + length(each.value.reviewer_user_ids) > 0 ? [1] : []
    content {
      teams = each.value.reviewer_team_ids
      users = each.value.reviewer_user_ids
    }
  }

  # Only the default branch may deploy to an environment (a PR branch cannot use the apply role).
  deployment_branch_policy {
    protected_branches     = false
    custom_branch_policies = true
  }
}

resource "github_repository_environment_deployment_policy" "main_only" {
  for_each       = var.environments
  repository     = github_repository.this.name
  environment    = github_repository_environment.this[each.key].environment
  branch_pattern = var.default_branch
}
