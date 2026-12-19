# github/repo-settings

GitHub repository settings as code (ADR 0011): merge policy, a branch ruleset with no bypass actors, Actions restrictions, and the Environments that gate `apply`. Credentials come from the provider; nothing secret is declared here.

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| github | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| environments | GitHub Environments used by the apply workflow (names are the env values from scripts/detect\_stacks.py and the OIDC trust). Reviewers are numeric GitHub team or user ids. | ```map(object({ reviewer_team_ids = optional(list(number), []) reviewer_user_ids = optional(list(number), []) prevent_self_review = optional(bool, true) wait_timer = optional(number, 0) }))``` | n/a | yes |
| repository | Repository name (without the org). The org comes from the provider owner. | `string` | n/a | yes |
| allowed\_action\_patterns | Third-party actions allowed to run (GitHub-owned actions are always allowed). Everything else is blocked. | `list(string)` | ```[ "aws-actions/configure-aws-credentials@*", "hashicorp/setup-terraform@*", "terraform-linters/setup-tflint@*" ]``` | no |
| default\_branch | n/a | `string` | `"main"` | no |
| required\_approvals | n/a | `number` | `1` | no |
| required\_status\_checks | Job names that must pass before merge (the `checks` job of .github/workflows/plan.yml). | `list(string)` | ```[ "checks" ]``` | no |
| secret\_scanning | Secret scanning and push protection. Free on public repos; on private repos it needs GitHub Advanced Security: set false only if the plan lacks it, and accept the gap. | `bool` | `true` | no |
| visibility | n/a | `string` | `"private"` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| environment\_reviewer\_teams | Required reviewer team ids per environment (empty list = no approval needed). |
| environments | n/a |
| repository | n/a |
| ruleset\_id | n/a |
<!-- END_TF_DOCS -->
