mock_provider "github" {}

variables {
  github_org        = "ztask"
  reviewer_team_ids = [4242]
}

run "stack_wires_reviewers_to_org_tooling_and_prod_only" {
  command = apply
  assert {
    condition     = toset(output.environments) == toset(["org", "tooling", "nonprod", "prod"])
    error_message = "the four environments used by the apply workflow"
  }
  assert {
    condition     = module.repo.environment_reviewer_teams["org"] == [4242] && module.repo.environment_reviewer_teams["tooling"] == [4242] && module.repo.environment_reviewer_teams["prod"] == [4242] && length(module.repo.environment_reviewer_teams["nonprod"]) == 0
    error_message = "org, tooling and prod need approval; nonprod applies after merge"
  }
}

run "reviewers_are_required" {
  command = plan
  variables {
    reviewer_team_ids = []
  }
  expect_failures = [var.reviewer_team_ids]
}
