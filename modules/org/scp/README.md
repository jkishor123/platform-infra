# org/scp

Creates service control policies and attaches them to the given targets (root, OU or account). Policy documents come from `org/scp-catalog`.

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| policies | SCPs to create and where to attach them. targets is label -> id (root/OU/account); labels must be static because ids of resources created in the same apply are unknown at plan time. An empty map creates the policy without attaching it. | ```map(object({ description = string content = string targets = map(string) }))``` | n/a | yes |
| tags | n/a | `map(string)` | `{}` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| attachments | policy -> target labels attached (ids are in state) |
| policy\_ids | n/a |
<!-- END_TF_DOCS -->
