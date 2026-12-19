# state/backend

Remote state buckets: encrypted, versioned, Object Lock (governance), access logging, cross-region replication and alarms (ADR 0005, ADR 0011). Native S3 locking; no DynamoDB.

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| name | Primary state bucket name (globally unique), e.g. ztask-tfstate-nonprod-<account-id>. | `string` | n/a | yes |
| org\_id | AWS Organization id (o-xxxx). Principals outside it are denied. | `string` | n/a | yes |
| replica\_name | Replica bucket name in the backup region. | `string` | n/a | yes |
| access\_log\_retention\_days | How long S3 server access logs are kept. | `number` | `365` | no |
| alarm\_actions | SNS topic ARNs notified by the replication alarms (on ALARM and OK). Empty = alarms exist but notify nobody; wire Phase 3d's topic here. | `list(string)` | `[]` | no |
| allowed\_account\_ids | Explicit account ids allowed to use the zone (control-plane zone). | `list(string)` | `[]` | no |
| allowed\_org\_paths | AWS Organizations paths allowed to use the zone, e.g. ["o-abc/r-ab12/ou-ab12-prod0001/*"]. Grows with accounts without policy edits. | `list(string)` | `[]` | no |
| noncurrent\_expiration\_days | How long old state versions are kept (audit/recovery window). | `number` | `90` | no |
| object\_lock\_retention\_days | Governance-mode default retention on state versions. Must be shorter than noncurrent\_expiration\_days or lifecycle could never expire old versions. | `number` | `30` | no |
| tags | n/a | `map(string)` | `{}` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| access\_log\_bucket\_arn | n/a |
| bucket\_arn | n/a |
| bucket\_name | n/a |
| kms\_key\_arn | n/a |
| replica\_bucket\_arn | n/a |
| replica\_kms\_key\_arn | n/a |
| replication\_alarm\_arns | n/a |
<!-- END_TF_DOCS -->
