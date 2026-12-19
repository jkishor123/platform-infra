# monitoring/security-alerts

Detective alerts (ADR 0010): EventBridge rules match CloudTrail events and publish to a CMK-encrypted SNS topic, optionally forwarding to a central bus. The event patterns follow the documented CloudTrail shape and have not been proven against real events.

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| rule\_scope | global = IAM/Organizations/sign-in events (CloudTrail delivers these to us-east-1 only), regional = audit-service tampering, all = rules valid in any region (root use, break-glass, pipeline role outside CI). Instantiate once per region: global+all in us-east-1, regional+all in each other allowed region. | `string` | n/a | yes |
| alarm\_source\_account\_ids | Accounts whose CloudWatch alarms may publish to this topic (e.g. tooling and log-archive replication alarms). Empty = only EventBridge can publish. | `list(string)` | `[]` | no |
| alert\_emails | Email subscribers of the alert topic (each must confirm the subscription). Empty = topic only. | `list(string)` | `[]` | no |
| break\_glass\_role\_pattern | Wildcard matched against the role that made an API call. Must keep matching the BreakGlass permission set (ADR 0008). | `string` | `"*AWSReservedSSO_BreakGlass_*"` | no |
| central\_event\_bus\_arn | Optional event bus in the security account that every alert is also forwarded to (central view). Null = alerts stay in this account. | `string` | `null` | no |
| key\_admin\_arns | Extra principals allowed to administer the topic's KMS key (the account root always can). | `list(string)` | `[]` | no |
| name | Prefix for resource names. | `string` | `"security-alerts"` | no |
| pipeline\_apply\_role\_pattern | Wildcard for the pipeline apply role (ADR 0004). | `string` | `"*:role/tf-apply"` | no |
| tags | n/a | `map(string)` | `{}` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| kms\_key\_arn | n/a |
| rule\_names | Active rule names by key. |
| rule\_patterns | Active event patterns (decoded) by key, for review and tests. |
| topic\_arn | n/a |
<!-- END_TF_DOCS -->
