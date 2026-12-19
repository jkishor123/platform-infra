# org/ou

Creates the organization's OUs from an `environments` map (env -> OU name). Only `prod` and `non-prod` are accepted
(ADR 0003). Output `env_to_ou_id` feeds `org/account`; env `shared` maps to the org root when `shared_at_root = true`.

Test: `cd modules/org/ou && terraform init -backend=false && terraform test`

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| environments | Map of environment name -> OU name. Only the OUs 'prod' and 'non-prod' are allowed. | `map(string)` | n/a | yes |
| root\_id | ID of the organization root (r-xxxx) that parents the OUs. | `string` | n/a | yes |
| shared\_at\_root | Map environment 'shared' to the org root so shared accounts (log-archive, tooling) sit outside both OUs. | `bool` | `true` | no |
| tags | Extra tags for the OUs. | `map(string)` | `{}` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| env\_to\_ou\_id | Environment name -> parent id (OU id, or the root id for 'shared'). Feed to the account module. |
| ou\_ids | OU name -> OU id. |
<!-- END_TF_DOCS -->
