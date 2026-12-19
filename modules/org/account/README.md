# org/account

Creates one AWS account in the OU for its `environment`. Fail-closed: an environment not in `env_to_ou_id` fails the plan.
Hard-coded safety: `close_on_deletion = false`, `prevent_destroy = true`, billing access DENY.
Mandatory inputs: `name` (`^[a-z0-9-]{3,40}$`, immutable), `email` (unique, monitored alias), `owner`, `cost_center`.
Tags applied: `env`, `owner`, `cost-center`, `pci-scope`, `managed-by`.

Usage: see `live/_org/main.tf`. Test: `cd modules/org/account && terraform init -backend=false && terraform test`

## Replacement semantics (provider v6, verify on upgrade)
`name` and `email` force replacement; `role_name` and `iam_user_access_to_billing` are creation-only (ignored after create,
so `access_role_arn` reflects the role name at creation). `parent_id` and tags update in place. A forced replacement hits
`prevent_destroy` and fails the plan by design.

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| cost\_center | Cost center for chargeback. Required. | `string` | n/a | yes |
| email | Unique root-user email. Must be a monitored shared alias, never a personal mailbox. | `string` | n/a | yes |
| env\_to\_ou\_id | Map environment -> parent id, from module org/ou output env\_to\_ou\_id. | `map(string)` | n/a | yes |
| environment | Environment; selects the parent OU. Unknown values fail (fail-closed). | `string` | n/a | yes |
| name | Account name, <env>-<workload>, e.g. prod-core. Treat as immutable. | `string` | n/a | yes |
| owner | Owning team/contact. Required. | `string` | n/a | yes |
| pci\_scope | True if the account is in PCI scope (drives account-level SCPs in a later phase). | `bool` | `false` | no |
| role\_name | Name of the admin role AWS creates in the new account (trusts the management account). | `string` | `"OrganizationAccountAccessRole"` | no |
| tags | Extra tags. | `map(string)` | `{}` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| access\_role\_arn | Role later phases assume to bootstrap the account. |
| arn | n/a |
| environment | n/a |
| id | AWS account id. |
| name | n/a |
| ou\_id | Parent (OU or root) id the account was placed in. |
<!-- END_TF_DOCS -->
