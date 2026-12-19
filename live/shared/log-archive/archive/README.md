# live/shared/log-archive/archive

Write-once audit archive (Object Lock GOVERNANCE, SSE-KMS, 13 months) in the **shared-log-archive** account. ADR 0007.
Applied by a human (`"apply": "manual"`): this is the evidence store, so its changes are reviewed and performed deliberately.
Order: `live/_org` (gives organization id + account ids) -> this stack -> `live/shared/security/audit` (needs `bucket_name`, `kms_key_arn`).
Deletion of the bucket, bucket policy or retention is denied to everyone but break-glass (see module tests).
