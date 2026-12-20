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
| forwarder\_role\_name\_pattern | Only IAM roles whose name matches this pattern (in any organization account) may put events on the bus: the forwarder role created by the security-alerts module is `<name>-forward-<region>`. Null = any principal of the organization (the old, weaker behaviour; keep non-null). | `string` | `"security-alerts-forward-*"` | no |
| forwarder\_role\_paths | IAM paths under which a forwarder role may live (the security-alerts module's `forward_role_path`): / for the management and security accounts, /workload/ for member accounts (their pipeline may only create roles there). | `list(string)` | ```[ "/", "/workload/" ]``` | no |
| name | n/a | `string` | `"security-alerts"` | no |
| tags | n/a | `map(string)` | `{}` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| bus\_arn | n/a |
| dlq\_arn | Dead-letter queue for failed deliveries from the bus rule to the alert topic. |
<!-- END_TF_DOCS -->
