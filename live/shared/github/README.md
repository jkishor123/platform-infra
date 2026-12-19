# live/shared/github

Repository settings as code (ADR 0011): default-branch ruleset (no bypass, CODEOWNERS review, required `checks`), restricted Actions,
read-only default workflow token, and the GitHub Environments `org`, `tooling`, `nonprod`, `prod` that gate `apply` (reviewers on org/tooling/prod, deploy from `main` only).

- **Manual apply** (`"apply": "manual"`): this stack changes the controls the pipeline itself relies on, and it talks to GitHub, not AWS.
  Run it from a workstation of a repository admin. Credentials: a GitHub App (`GITHUB_APP_ID`, `GITHUB_APP_INSTALLATION_ID`, `GITHUB_APP_PEM_FILE`: the key contents) or a short-lived fine-grained token (`GITHUB_TOKEN`). Never in the repo, never in tfvars.
- `ci.json` has a placeholder AWS account id only because the stack detector requires the field; there is no AWS account behind this stack. CI must not try to assume an AWS role for it.
- Required input: `reviewer_team_ids` (see variables.tf). Put it in an untracked `terraform.tfvars`.
- First apply on an EXISTING repository: `terraform import 'module.repo.github_repository.this' <repo>` first, then review the plan; do not let Terraform create a second repository.
- Environment reviewers on a private repository need a GitHub plan that supports them (Team/Enterprise). Secret scanning on private repositories needs GitHub Advanced Security: set `secret_scanning = false` in the module call if the plan lacks it.
- Not proven locally: nothing here ran against GitHub. Mock-provider tests only; the first real plan is the real test.
- State: add the S3 backend per `docs/runbooks/bootstrap.md` before the first apply (this stack's state holds no secrets, but it is the record of the controls).
