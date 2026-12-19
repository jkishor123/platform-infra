# audit/log-archive

Write-once archive for CloudTrail, Config and flow logs with a cross-region replica, KMS keys and server access logs (ADR 0007). Lives in the log-archive account; instantiate with a `replica` provider alias.

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| bucket\_name | Archive bucket name (globally unique). | `string` | n/a | yes |
| management\_account\_id | Management account id (the org trail's AWSLogs/<id> prefix). | `string` | n/a | yes |
| organization\_id | AWS Organization id (o-...). Only this organization's services may write. | `string` | n/a | yes |
| trail\_owner\_account\_id | Account that creates the organization trail (delegated admin = shared-security). | `string` | n/a | yes |
| access\_log\_retention\_days | How long S3 server access logs of the archive buckets are kept. | `number` | `365` | no |
| access\_logging\_enabled | Server access logs for the archive and replica. Keep true. False only for emulators that reject PutBucketLogging on a bucket-owner-enforced target (Moto). | `bool` | `true` | no |
| alarm\_actions | SNS topic ARNs notified when replication fails or lags (and when it recovers). Empty = alarms exist but notify nobody; wire the Phase 3d topic here. | `list(string)` | `[]` | no |
| break\_glass\_principal\_arns | Only these principals may bypass governance retention (ArnLike patterns). | `list(string)` | ```[ "arn:aws:iam::*:role/aws-reserved/sso.amazonaws.com/*/AWSReservedSSO_BreakGlass_*" ]``` | no |
| hot\_days | Days in the Standard storage class before moving to Glacier Instant Retrieval (PCI: at least 3 months immediately available). | `number` | `95` | no |
| member\_account\_ids | Organization account ids allowed to deliver Config/flow logs by aws:SourceAccount (the documented condition). Complements aws:SourceOrgID, which not every service sets. Add new accounts here. | `list(string)` | `[]` | no |
| pipeline\_principal\_arns | Roles that may change the bucket POLICY (so this stack can be maintained by the pipeline). They can never bypass retention, change Object Lock, or delete the bucket: that stays break-glass only. | `list(string)` | ```[ "arn:aws:iam::*:role/tf-apply" ]``` | no |
| reader\_role\_arns | Exact role ARNs (no wildcards) that may read and decrypt the archive: security investigators / Athena. | `list(string)` | `[]` | no |
| replica\_bucket\_name | Backup-region (eu-west-3) replica bucket. Null = <bucket\_name>-replica. | `string` | `null` | no |
| retention\_days | Object Lock (GOVERNANCE) default retention and the earliest expiry. 395 = 13 months (PCI DSS 10.5.1: 12 months, 3 immediately available). | `number` | `395` | no |
| tags | n/a | `map(string)` | `{}` | no |
| trail\_name | n/a | `string` | `"org-trail"` | no |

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
