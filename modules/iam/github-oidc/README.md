# iam/github-oidc

GitHub OIDC provider and the CI roles: a read-only `tf-plan` role and a write `tf-apply` role, trusted only for the configured repository (and, for apply, a GitHub Environment), with a permissions boundary (ADR 0004).

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| apply\_environment | GitHub Environment that may assume tf-apply: org (management account), tooling (state/CI account), nonprod or prod. | `string` | n/a | yes |
| github\_org | GitHub organization allowed to assume the roles. | `string` | n/a | yes |
| github\_repo | GitHub repository (without org) allowed to assume the roles. | `string` | n/a | yes |
| state\_bucket\_arn | ARN of the state bucket for this account's trust zone. | `string` | n/a | yes |
| state\_key\_prefix | Only prefix these roles may touch in the bucket, e.g. accounts/123456789012/. | `string` | n/a | yes |
| state\_kms\_key\_arn | ARN of the KMS key encrypting that bucket. | `string` | n/a | yes |
| allow\_placeholder\_repo | Emulator-only escape hatch for the placeholder repo name. Must stay false for real AWS. | `bool` | `false` | no |
| create\_oidc\_provider | Create the GitHub OIDC provider in this account (only one per account is allowed). | `bool` | `true` | no |
| denied\_state\_object\_arns | State object ARNs (e.g. other zones' bucket/*) this account's apply role must never read or write, even though it is PowerUser. | `list(string)` | `[]` | no |
| existing\_oidc\_provider\_arn | ARN of an existing GitHub OIDC provider when create\_oidc\_provider = false. | `string` | `""` | no |
| protected\_state\_arns | State buckets, bucket/* and KMS key ARNs whose CONFIGURATION this account's pipeline must never change (boundary deny). Required for the tooling account. | `list(string)` | `[]` | no |
| tags | n/a | `map(string)` | `{}` | no |
| workload\_role\_path | IAM path under which tf-apply (and every role it creates) may create/change roles. Roles outside it (OrganizationAccountAccessRole, SSO roles, the CI roles) are untouchable by the pipeline. | `string` | `"/workload/"` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| apply\_role\_arn | n/a |
| oidc\_provider\_arn | n/a |
| plan\_role\_arn | n/a |
<!-- END_TF_DOCS -->
