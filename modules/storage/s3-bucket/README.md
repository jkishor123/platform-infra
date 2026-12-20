# storage/s3-bucket

A private, encrypted, versioned S3 bucket for a product team. Catalog module: teams call it **by git tag** from `live/<env>/<account>/<team>/<stack>/` (ADR 0012, ADR 0014):

```hcl
module "bucket" {
  source = "git::https://github.com/jkishor123/platform-infra.git//modules/storage/s3-bucket?ref=storage-s3-bucket-v1.0.0"

  team        = "payments"
  service     = "checkout"
  environment = "sandbox"
  owner       = "payments-team"
  name        = "uploads"
}
```

## What you get (secure by default, not switchable)

- Name `<team>-<service>-<name>-<environment>-<account id>` (at most 63 characters, validated).
- All four public-access-block settings on; ACLs disabled (`BucketOwnerEnforced`); `force_destroy = false` (a non-empty bucket cannot be destroyed by an apply).
- Versioning on; lifecycle expires noncurrent versions (default 90 days) and aborts incomplete multipart uploads (7 days).
- Bucket policy denies plain HTTP and TLS older than 1.2 for everyone. The module adds **no Allow statements**: grant access with an identity policy on the consumer.
- Default encryption: **SSE-S3 (AES-256)** unless `kms_key_arn` is set (then SSE-KMS with S3 Bucket Keys). `data_classification = "pci"` **requires** a customer-managed key (precondition). Why SSE-S3 by default: it is free, has no key policy for 80 developers to get wrong, and meets "encrypted at rest"; a CMK adds separation of duties, which cardholder data needs, so PCI buckets are forced onto one.
- Optional server-access logging to an existing log bucket (`access_log_target`); the module never creates or logs into itself.

## Connection details (the platform convention)

With `publish_to_ssm = true` (default) the module writes **non-secret identifiers** to SSM Parameter Store (type `String`):

| Parameter | Value |
|---|---|
| `/<team>/<service>/<environment>/<name>/bucket_name` | bucket name |
| `/<team>/<service>/<environment>/<name>/bucket_arn` | bucket ARN |

Convention for every catalog module: `/<team>/<service>/<env>/<resource name>/<attribute>`, lower case, attribute in snake case. Secrets (passwords, keys) never go to these parameters; a module that has secrets publishes them to Secrets Manager under the same prefix. A consumer's IAM policy can grant `ssm:GetParameter*` on `/<team>/<service>/<env>/*`.

## Tags

The module sets `team`, `service`, `env`, `owner` and `managed-by` on every resource and they cannot be overridden through `tags`. The stack's `_platform.tf` sets the same `team`, `owner` and `managed-by` as provider `default_tags` as a backstop.

## Not provided

Cross-region replication, Object Lock, event notifications and bucket-level Allow policies (cross-account access) are not offered; ask the platform team for a new module version rather than working around the module.

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| environment | Environment of the account the stack is deployed to. | `string` | n/a | yes |
| owner | Accountable owner (a team alias or mailbox, no personal data). Becomes the `owner` tag, which the organization tag policy and cost allocation use. | `string` | n/a | yes |
| service | Service the bucket belongs to; second segment of the bucket name and of the SSM path. | `string` | n/a | yes |
| team | Owning team (the folder name under live/<env>/<account>/). Prefixes every name and is the first segment of the SSM path. | `string` | n/a | yes |
| abort\_incomplete\_multipart\_days | Days after which incomplete multipart uploads are aborted. | `number` | `7` | no |
| access\_log\_target | Optional server-access-log destination: an existing log bucket (not this one) and key prefix. Null disables access logging (data events are in the organization trail for protected buckets; see docs/EXCEPTIONS.md). | ```object({ bucket_name = string prefix = optional(string) })``` | `null` | no |
| data\_classification | internal \| confidential \| pci. `pci` requires kms\_key\_arn (customer-managed key); the default SSE-S3 is not accepted for cardholder data. | `string` | `"internal"` | no |
| kms\_key\_arn | Customer-managed KMS key for default encryption (SSE-KMS with S3 Bucket Keys). Null uses SSE-S3 (AES-256). The key policy must allow the bucket's writers and readers; this module does not manage keys. | `string` | `null` | no |
| name | Short purpose of the bucket (for example uploads). Last part of the bucket name; also the resource segment of the SSM parameter names. | `string` | `"data"` | no |
| noncurrent\_version\_expiration\_days | Days after which noncurrent object versions are deleted (versioning is always on, so this bounds storage cost). | `number` | `90` | no |
| publish\_to\_ssm | Publish bucket name and ARN (never secrets) to SSM Parameter Store under /<team>/<service>/<environment>/<name>/<attribute>. | `bool` | `true` | no |
| tags | Extra tags. The module always sets team, service, env, owner and managed-by, and those cannot be overridden. | `map(string)` | `{}` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| bucket\_arn | Bucket ARN. Grant access with an identity policy on the consumer; this module attaches no Allow statements. |
| bucket\_name | Bucket name. |
| ssm\_parameter\_names | Names of the SSM parameters that were published (empty when publish\_to\_ssm is false). |
<!-- END_TF_DOCS -->
