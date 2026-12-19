# Credentials are NOT declared anywhere in this repository. Supply them in the shell that runs `terraform` (never in a tfvars file):
#   GitHub App (preferred): GITHUB_APP_ID, GITHUB_APP_INSTALLATION_ID, GITHUB_APP_PEM_FILE (the key CONTENTS, not a path; keep it outside the repo and verify against the provider docs before the first apply)
#   or a fine-grained token: GITHUB_TOKEN (repository administration + environments, this repository only, short expiry)
provider "github" {
  owner = var.github_org
}
