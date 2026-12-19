# access/identity-center

IAM Identity Center as code: groups, permission sets (managed and inline policies) and account assignments. Prod and shared accounts accept only allow-listed permission sets and admin groups (ADR 0008).

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| assignments | Group -> permission set -> account ids. | ```list(object({ group = string permission_set = string accounts = list(string) }))``` | n/a | yes |
| groups | Directory groups to create (name -> description). Membership is managed in the directory, not here. | `map(string)` | n/a | yes |
| permission\_sets | Permission sets. admin = true marks an administrator-class set (extra guards apply). | ```map(object({ description = string session_duration = string managed_policy_arns = list(string) inline_policy = optional(string) admin = optional(bool, false) }))``` | n/a | yes |
| prod\_account\_ids | Account ids in the prod OU. Required and non-empty: an empty list would silently switch the prod guard off. | `list(string)` | n/a | yes |
| prod\_admin\_groups | Groups allowed to hold any permission set in prod (break-glass). | `list(string)` | ```[ "break-glass" ]``` | no |
| prod\_allowed\_permission\_sets | Permission sets any group may hold in a prod account. Everything else needs a group in prod\_admin\_groups. | `list(string)` | ```[ "ReadOnly", "SecurityAudit" ]``` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| assignment\_count | n/a |
| assignments | Every group/permission-set/account assignment (key -> details), for review and tests. |
| group\_ids | n/a |
| permission\_set\_arns | n/a |
<!-- END_TF_DOCS -->
