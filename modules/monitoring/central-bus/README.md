# monitoring/central-bus

Central alert bus in the security account: member accounts forward alert events here and one rule publishes them to the alert topic (ADR 0010).

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| organization\_id | Only principals of this organization may put events on the bus. | `string` | n/a | yes |
| sns\_topic\_arn | Topic every forwarded alert is published to (the security account's alert topic). | `string` | n/a | yes |
| name | n/a | `string` | `"security-alerts"` | no |
| tags | n/a | `map(string)` | `{}` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| bus\_arn | n/a |
<!-- END_TF_DOCS -->
