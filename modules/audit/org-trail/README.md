# audit/org-trail

One organization trail for every account and region, created from the delegated-admin (security) account (ADR 0007).

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| archive\_bucket\_name | n/a | `string` | n/a | yes |
| archive\_kms\_key\_arn | n/a | `string` | n/a | yes |
| config\_aggregator\_enabled | Organization-wide Config aggregator (needs the config delegated admin registration). | `bool` | `true` | no |
| data\_event\_bucket\_arns | Buckets whose object-level (data) events are logged: the Terraform state buckets (ADR 0005). Object-level logging for every bucket is too costly; extend per PCI scope. | `list(string)` | `[]` | no |
| tags | n/a | `map(string)` | `{}` | no |
| trail\_name | n/a | `string` | `"org-trail"` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| trail\_arn | n/a |
<!-- END_TF_DOCS -->
