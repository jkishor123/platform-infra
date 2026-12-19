module "repo" {
  source     = "../../../modules/github/repo-settings"
  repository = var.repository

  environments = {
    org     = { reviewer_team_ids = var.reviewer_team_ids }
    tooling = { reviewer_team_ids = var.reviewer_team_ids }
    nonprod = {} # applied automatically after merge; the plan summary is still reviewed on the PR
    prod    = { reviewer_team_ids = var.reviewer_team_ids, wait_timer = 5 }
  }
}
