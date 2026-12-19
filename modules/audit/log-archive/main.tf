# Write-once archive for CloudTrail, Config and flow logs (ADR 0007). Lives in the log-archive account.
data "aws_caller_identity" "this" {}

data "aws_region" "primary" {}
data "aws_region" "replica" {
  provider = aws.replica
}

locals {
  account_id          = data.aws_caller_identity.this.account_id
  replica_bucket_name = coalesce(var.replica_bucket_name, "${var.bucket_name}-replica")
  logs_bucket_name    = "${var.bucket_name}-logs"
  rlogs_bucket_name   = "${var.bucket_name}-rlogs"
  bucket_arn          = "arn:aws:s3:::${var.bucket_name}"
  trail_arn           = "arn:aws:cloudtrail:*:${var.trail_owner_account_id}:trail/${var.trail_name}"
  tags                = merge(var.tags, { "managed-by" = "terraform", "data-class" = "audit-log" })
}

# ---- KMS ----
data "aws_iam_policy_document" "key" {
  #checkov:skip=CKV_AWS_111:KMS key policies always use Resource "*" (the key itself); constraints are the principals and conditions below
  #checkov:skip=CKV_AWS_356:Resource "*" in a key policy means this key only
  #checkov:skip=CKV_AWS_109:account-root kms:* is the standard way to keep the key administrable through IAM; there is no wildcard principal
  statement {
    sid       = "AccountAdministration"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${local.account_id}:root"]
    }
  }
  statement {
    sid       = "DenyKeyDestructionExceptBreakGlass"
    effect    = "Deny"
    actions   = ["kms:ScheduleKeyDeletion", "kms:DisableKey", "kms:PutKeyPolicy"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnNotLike"
      variable = "aws:PrincipalArn"
      values   = concat(var.break_glass_principal_arns, var.pipeline_principal_arns)
    }
  }
  dynamic "statement" {
    for_each = length(var.reader_role_arns) == 0 ? [] : [1]
    content {
      sid       = "ReadersDecrypt"
      actions   = ["kms:Decrypt", "kms:DescribeKey"]
      resources = ["*"]
      principals {
        type        = "AWS"
        identifiers = var.reader_role_arns
      }
    }
  }
  dynamic "statement" {
    for_each = length(var.member_account_ids) == 0 ? [] : [1]
    content {
      sid       = "ConfigAndLogDeliveryEncryptByAccount"
      actions   = ["kms:GenerateDataKey*", "kms:Encrypt", "kms:DescribeKey"]
      resources = ["*"]
      principals {
        type        = "Service"
        identifiers = ["config.amazonaws.com", "delivery.logs.amazonaws.com"]
      }
      condition {
        test     = "StringEquals"
        variable = "aws:SourceAccount"
        values   = var.member_account_ids
      }
    }
  }
  statement {
    sid       = "CloudTrailEncrypt"
    actions   = ["kms:GenerateDataKey*", "kms:DescribeKey"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringLike"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }
  statement {
    sid       = "ConfigAndLogDeliveryEncrypt"
    actions   = ["kms:GenerateDataKey*", "kms:Encrypt", "kms:DescribeKey"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["config.amazonaws.com", "delivery.logs.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceOrgID"
      values   = [var.organization_id]
    }
  }
}

resource "aws_kms_key" "archive" {
  description             = "Audit log archive (${var.bucket_name})"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.key.json
  tags                    = local.tags

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_kms_alias" "archive" {
  name          = "alias/audit-log-archive"
  target_key_id = aws_kms_key.archive.key_id
}

# ---- bucket ----
resource "aws_s3_bucket" "archive" {
  bucket              = var.bucket_name
  object_lock_enabled = true
  tags                = local.tags

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_logging" "archive" {
  count         = var.access_logging_enabled ? 1 : 0
  bucket        = aws_s3_bucket.archive.id
  target_bucket = aws_s3_bucket.logs.id
  target_prefix = "archive/"
}

resource "aws_s3_bucket_notification" "archive" {
  bucket      = aws_s3_bucket.archive.id
  eventbridge = true
}

resource "aws_s3_bucket_versioning" "archive" {
  bucket = aws_s3_bucket.archive.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "archive" {
  bucket = aws_s3_bucket.archive.id
  rule {
    bucket_key_enabled = true
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.archive.arn
    }
  }
}

resource "aws_s3_bucket_public_access_block" "archive" {
  bucket                  = aws_s3_bucket.archive.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "archive" {
  bucket = aws_s3_bucket.archive.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_object_lock_configuration" "archive" {
  bucket = aws_s3_bucket.archive.id
  rule {
    default_retention {
      mode = "GOVERNANCE"
      days = var.retention_days
    }
  }
  depends_on = [aws_s3_bucket_versioning.archive]
}

resource "aws_s3_bucket_lifecycle_configuration" "archive" {
  bucket = aws_s3_bucket.archive.id
  rule {
    id     = "tier-then-expire"
    status = "Enabled"
    filter {}
    transition {
      days          = var.hot_days
      storage_class = "GLACIER_IR"
    }
    expiration {
      days = var.retention_days + 30
    }
    noncurrent_version_expiration {
      noncurrent_days = var.retention_days + 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
  depends_on = [aws_s3_bucket_versioning.archive]
}

data "aws_iam_policy_document" "bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [local.bucket_arn, "${local.bucket_arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
  # Only break-glass may bypass retention, change Object Lock or delete the bucket.
  statement {
    sid       = "DenyRetentionBypassExceptBreakGlass"
    effect    = "Deny"
    actions   = ["s3:BypassGovernanceRetention", "s3:PutBucketObjectLockConfiguration", "s3:DeleteBucket"]
    resources = [local.bucket_arn, "${local.bucket_arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnNotLike"
      variable = "aws:PrincipalArn"
      values   = var.break_glass_principal_arns
    }
  }
  # The pipeline may maintain the policy itself (otherwise this stack could never be changed after the first apply).
  statement {
    sid       = "DenyPolicyChangesExceptPipeline"
    effect    = "Deny"
    actions   = ["s3:PutBucketPolicy", "s3:DeleteBucketPolicy"]
    resources = [local.bucket_arn]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnNotLike"
      variable = "aws:PrincipalArn"
      values   = concat(var.break_glass_principal_arns, var.pipeline_principal_arns)
    }
  }
  dynamic "statement" {
    for_each = length(var.reader_role_arns) == 0 ? [] : [1]
    content {
      sid       = "ReadersRead"
      actions   = ["s3:GetObject", "s3:GetObjectVersion", "s3:ListBucket", "s3:GetBucketLocation"]
      resources = [local.bucket_arn, "${local.bucket_arn}/*"]
      principals {
        type        = "AWS"
        identifiers = var.reader_role_arns
      }
    }
  }
  dynamic "statement" {
    for_each = length(var.member_account_ids) == 0 ? [] : [1]
    content {
      sid       = "ConfigAndFlowLogsByAccount"
      actions   = ["s3:PutObject", "s3:GetBucketAcl", "s3:ListBucket"]
      resources = [local.bucket_arn, "${local.bucket_arn}/config/AWSLogs/*", "${local.bucket_arn}/flow-logs/AWSLogs/*"]
      principals {
        type        = "Service"
        identifiers = ["config.amazonaws.com", "delivery.logs.amazonaws.com"]
      }
      condition {
        test     = "StringEquals"
        variable = "aws:SourceAccount"
        values   = var.member_account_ids
      }
    }
  }
  statement {
    sid       = "CloudTrailAclCheck"
    actions   = ["s3:GetBucketAcl"]
    resources = [local.bucket_arn]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringLike"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }
  statement {
    sid       = "CloudTrailWrite"
    actions   = ["s3:PutObject"]
    resources = ["${local.bucket_arn}/AWSLogs/${var.organization_id}/*", "${local.bucket_arn}/AWSLogs/${var.management_account_id}/*", "${local.bucket_arn}/AWSLogs/${var.trail_owner_account_id}/*"]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringLike"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "s3:x-amz-acl"
      values   = ["bucket-owner-full-control"]
    }
  }
  statement {
    sid       = "ConfigAndFlowLogsAclCheck"
    actions   = ["s3:GetBucketAcl", "s3:ListBucket"]
    resources = [local.bucket_arn]
    principals {
      type        = "Service"
      identifiers = ["config.amazonaws.com", "delivery.logs.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceOrgID"
      values   = [var.organization_id]
    }
  }
  statement {
    sid       = "ConfigAndFlowLogsWrite"
    actions   = ["s3:PutObject"]
    resources = ["${local.bucket_arn}/config/AWSLogs/*", "${local.bucket_arn}/flow-logs/AWSLogs/*"]
    principals {
      type        = "Service"
      identifiers = ["config.amazonaws.com", "delivery.logs.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceOrgID"
      values   = [var.organization_id]
    }
    condition {
      test     = "StringEquals"
      variable = "s3:x-amz-acl"
      values   = ["bucket-owner-full-control"]
    }
  }
}

resource "aws_s3_bucket_policy" "archive" {
  bucket = aws_s3_bucket.archive.id
  policy = data.aws_iam_policy_document.bucket.json
  depends_on = [
    aws_s3_bucket_public_access_block.archive,
    aws_s3_bucket_object_lock_configuration.archive,
  ]
}

# ---- server access logs (one log bucket per region: S3 requires the target in the source bucket's region) ----
resource "aws_s3_bucket" "logs" {
  #checkov:skip=CKV_AWS_18: this IS the access-log target; logging it onto itself or a further bucket only recurses
  #checkov:skip=CKV_AWS_144: access logs are re-creatable, not the evidence itself; the evidence store is replicated
  #checkov:skip=CKV_AWS_145: S3 server access log delivery supports SSE-S3 only (KMS and Object Lock targets are rejected by the service)
  #checkov:skip=CKV2_AWS_62: nothing consumes events from a log bucket
  bucket = local.logs_bucket_name
  tags   = local.tags
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "logs" {
  bucket = aws_s3_bucket.logs.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "logs" {
  bucket                  = aws_s3_bucket.logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    id     = "expire-access-logs"
    status = "Enabled"
    filter {}
    expiration {
      days = var.access_log_retention_days
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
  depends_on = [aws_s3_bucket_versioning.logs]
}

data "aws_iam_policy_document" "logs" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = ["arn:aws:s3:::${local.logs_bucket_name}", "arn:aws:s3:::${local.logs_bucket_name}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
  statement {
    sid       = "AllowS3LogDelivery"
    actions   = ["s3:PutObject"]
    resources = ["arn:aws:s3:::${local.logs_bucket_name}/*"]
    principals {
      type        = "Service"
      identifiers = ["logging.s3.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:s3:::${var.bucket_name}"]
    }
  }
}

resource "aws_s3_bucket_policy" "logs" {
  bucket     = aws_s3_bucket.logs.id
  policy     = data.aws_iam_policy_document.logs.json
  depends_on = [aws_s3_bucket_public_access_block.logs]
}

resource "aws_s3_bucket" "rlogs" {
  #checkov:skip=CKV_AWS_18: this IS the access-log target; logging it onto itself or a further bucket only recurses
  #checkov:skip=CKV_AWS_144: access logs are re-creatable, not the evidence itself; the evidence store is replicated
  #checkov:skip=CKV_AWS_145: S3 server access log delivery supports SSE-S3 only (KMS and Object Lock targets are rejected by the service)
  #checkov:skip=CKV2_AWS_62: nothing consumes events from a log bucket
  provider = aws.replica
  bucket   = local.rlogs_bucket_name
  tags     = local.tags
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "rlogs" {
  provider = aws.replica
  bucket   = aws_s3_bucket.rlogs.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "rlogs" {
  provider = aws.replica
  bucket   = aws_s3_bucket.rlogs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "rlogs" {
  provider                = aws.replica
  bucket                  = aws_s3_bucket.rlogs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "rlogs" {
  provider = aws.replica
  bucket   = aws_s3_bucket.rlogs.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "rlogs" {
  provider = aws.replica
  bucket   = aws_s3_bucket.rlogs.id
  rule {
    id     = "expire-access-logs"
    status = "Enabled"
    filter {}
    expiration {
      days = var.access_log_retention_days
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
  depends_on = [aws_s3_bucket_versioning.rlogs]
}

data "aws_iam_policy_document" "rlogs" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = ["arn:aws:s3:::${local.rlogs_bucket_name}", "arn:aws:s3:::${local.rlogs_bucket_name}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
  statement {
    sid       = "AllowS3LogDelivery"
    actions   = ["s3:PutObject"]
    resources = ["arn:aws:s3:::${local.rlogs_bucket_name}/*"]
    principals {
      type        = "Service"
      identifiers = ["logging.s3.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:s3:::${local.replica_bucket_name}"]
    }
  }
}

resource "aws_s3_bucket_policy" "rlogs" {
  provider   = aws.replica
  bucket     = aws_s3_bucket.rlogs.id
  policy     = data.aws_iam_policy_document.rlogs.json
  depends_on = [aws_s3_bucket_public_access_block.rlogs]
}

# ---- replica in the backup region (eu-west-3): same write-once guarantees, own key ----
# Constraints worth knowing: replication copies objects written AFTER it is enabled, not existing ones; lifecycle actions are not replicated
# (the replica carries its own); delete markers are NOT replicated, so deleting in the primary can never remove the backup copy; replicas keep
# the source's Object Lock retention because the role may read it.
data "aws_iam_policy_document" "key_replica" {
  #checkov:skip=CKV_AWS_111:KMS key policies always use Resource "*" (the key itself); constraints are the principals and conditions below
  #checkov:skip=CKV_AWS_356:Resource "*" in a key policy means this key only
  #checkov:skip=CKV_AWS_109:account-root kms:* is the standard way to keep the key administrable through IAM; there is no wildcard principal
  statement {
    sid       = "AccountAdminViaIam"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${local.account_id}:root"]
    }
  }
  statement {
    sid       = "DenyKeyDestructionExceptBreakGlass"
    effect    = "Deny"
    actions   = ["kms:ScheduleKeyDeletion", "kms:DisableKey", "kms:PutKeyPolicy"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnNotLike"
      variable = "aws:PrincipalArn"
      values   = concat(var.break_glass_principal_arns, var.pipeline_principal_arns)
    }
  }
  dynamic "statement" {
    for_each = length(var.reader_role_arns) == 0 ? [] : [1]
    content {
      sid       = "ReadersDecrypt"
      actions   = ["kms:Decrypt", "kms:DescribeKey"]
      resources = ["*"]
      principals {
        type        = "AWS"
        identifiers = var.reader_role_arns
      }
    }
  }
}

resource "aws_kms_key" "replica" {
  provider                = aws.replica
  description             = "Audit log archive replica (${local.replica_bucket_name})"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.key_replica.json
  tags                    = local.tags

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_kms_alias" "replica" {
  provider      = aws.replica
  name          = "alias/audit-log-archive-replica"
  target_key_id = aws_kms_key.replica.key_id
}

resource "aws_s3_bucket" "replica" {
  #checkov:skip=CKV_AWS_144: this is the replica; replicating the replica again adds nothing (the primary replicates to it)
  provider            = aws.replica
  bucket              = local.replica_bucket_name
  object_lock_enabled = true
  tags                = local.tags

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_logging" "replica" {
  count         = var.access_logging_enabled ? 1 : 0
  provider      = aws.replica
  bucket        = aws_s3_bucket.replica.id
  target_bucket = aws_s3_bucket.rlogs.id
  target_prefix = "replica/"
}

resource "aws_s3_bucket_notification" "replica" {
  provider    = aws.replica
  bucket      = aws_s3_bucket.replica.id
  eventbridge = true
}

resource "aws_s3_bucket_versioning" "replica" {
  provider = aws.replica
  bucket   = aws_s3_bucket.replica.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "replica" {
  provider = aws.replica
  bucket   = aws_s3_bucket.replica.id
  rule {
    bucket_key_enabled = true
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.replica.arn
    }
  }
}

resource "aws_s3_bucket_public_access_block" "replica" {
  provider                = aws.replica
  bucket                  = aws_s3_bucket.replica.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "replica" {
  provider = aws.replica
  bucket   = aws_s3_bucket.replica.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_object_lock_configuration" "replica" {
  provider = aws.replica
  bucket   = aws_s3_bucket.replica.id
  rule {
    default_retention {
      mode = "GOVERNANCE"
      days = var.retention_days
    }
  }
  depends_on = [aws_s3_bucket_versioning.replica]
}

resource "aws_s3_bucket_lifecycle_configuration" "replica" {
  provider = aws.replica
  bucket   = aws_s3_bucket.replica.id
  rule {
    id     = "tier-then-expire"
    status = "Enabled"
    filter {}
    transition {
      days          = var.hot_days
      storage_class = "GLACIER_IR"
    }
    expiration {
      days = var.retention_days + 30
    }
    noncurrent_version_expiration {
      noncurrent_days = var.retention_days + 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
  depends_on = [aws_s3_bucket_versioning.replica]
}

data "aws_iam_policy_document" "replica" {
  # Same protection as the primary: nobody but break-glass and the pipeline may rewrite this policy (3e review M6).
  statement {
    sid       = "DenyPolicyChangesExceptPipeline"
    effect    = "Deny"
    actions   = ["s3:PutBucketPolicy", "s3:DeleteBucketPolicy"]
    resources = ["arn:aws:s3:::${local.replica_bucket_name}"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnNotLike"
      variable = "aws:PrincipalArn"
      values   = concat(var.break_glass_principal_arns, var.pipeline_principal_arns)
    }
  }
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = ["arn:aws:s3:::${local.replica_bucket_name}", "arn:aws:s3:::${local.replica_bucket_name}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
  statement {
    sid       = "DenyRetentionBypassExceptBreakGlass"
    effect    = "Deny"
    actions   = ["s3:BypassGovernanceRetention", "s3:PutBucketObjectLockConfiguration", "s3:DeleteBucket"]
    resources = ["arn:aws:s3:::${local.replica_bucket_name}", "arn:aws:s3:::${local.replica_bucket_name}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnNotLike"
      variable = "aws:PrincipalArn"
      values   = var.break_glass_principal_arns
    }
  }
  dynamic "statement" {
    for_each = length(var.reader_role_arns) == 0 ? [] : [1]
    content {
      sid       = "ReadersRead"
      actions   = ["s3:GetObject", "s3:GetObjectVersion", "s3:ListBucket", "s3:GetBucketLocation"]
      resources = ["arn:aws:s3:::${local.replica_bucket_name}", "arn:aws:s3:::${local.replica_bucket_name}/*"]
      principals {
        type        = "AWS"
        identifiers = var.reader_role_arns
      }
    }
  }
}

resource "aws_s3_bucket_policy" "replica" {
  provider = aws.replica
  bucket   = aws_s3_bucket.replica.id
  policy   = data.aws_iam_policy_document.replica.json
  depends_on = [
    aws_s3_bucket_public_access_block.replica,
    aws_s3_bucket_object_lock_configuration.replica,
  ]
}

# ---- replication ----
resource "aws_iam_role" "replication" {
  name = "audit-archive-replication"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "s3.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = { StringEquals = { "aws:SourceAccount" = local.account_id }, ArnLike = { "aws:SourceArn" = local.bucket_arn } }
    }]
  })
  tags = local.tags
}

resource "aws_iam_role_policy" "replication" {
  name = "replicate-audit-archive"
  role = aws_iam_role.replication.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["s3:GetReplicationConfiguration", "s3:ListBucket"], Resource = aws_s3_bucket.archive.arn },
      { Effect = "Allow", Action = ["s3:GetObjectVersionForReplication", "s3:GetObjectVersionAcl", "s3:GetObjectVersionTagging", "s3:GetObjectRetention", "s3:GetObjectLegalHold"], Resource = "${aws_s3_bucket.archive.arn}/*" },
      { Effect = "Allow", Action = ["s3:ReplicateObject", "s3:ReplicateTags"], Resource = "${aws_s3_bucket.replica.arn}/*" },
      { Effect = "Allow", Action = "kms:Decrypt", Resource = aws_kms_key.archive.arn, Condition = { StringLike = { "kms:ViaService" = "s3.${data.aws_region.primary.region}.amazonaws.com" } } },
      { Effect = "Allow", Action = ["kms:Encrypt", "kms:GenerateDataKey"], Resource = aws_kms_key.replica.arn, Condition = { StringLike = { "kms:ViaService" = "s3.${data.aws_region.replica.region}.amazonaws.com" } } },
    ]
  })
}

resource "aws_s3_bucket_replication_configuration" "archive" {
  bucket = aws_s3_bucket.archive.id
  role   = aws_iam_role.replication.arn

  rule {
    id       = "archive-to-backup-region"
    status   = "Enabled"
    priority = 0
    filter {}
    # A delete in the primary must never remove the backup copy.
    delete_marker_replication {
      status = "Disabled"
    }
    source_selection_criteria {
      sse_kms_encrypted_objects {
        status = "Enabled"
      }
    }
    destination {
      bucket        = aws_s3_bucket.replica.arn
      storage_class = "STANDARD"
      encryption_configuration {
        replica_kms_key_id = aws_kms_key.replica.arn
      }
      replication_time {
        status = "Enabled"
        time {
          minutes = 15
        }
      }
      metrics {
        status = "Enabled"
        event_threshold {
          minutes = 15
        }
      }
    }
  }

  depends_on = [aws_s3_bucket_versioning.archive, aws_s3_bucket_versioning.replica, aws_s3_bucket_object_lock_configuration.archive]
}

# Silent replication failure would leave the backup region stale without anyone noticing.
resource "aws_cloudwatch_metric_alarm" "replication" {
  for_each = {
    failed = { metric = "OperationsFailedReplication", statistic = "Sum", threshold = 0, description = "Audit archive replication to the backup region is failing" }
    slow   = { metric = "ReplicationLatency", statistic = "Maximum", threshold = 900, description = "Audit archive replication is slower than the 15 minute target" }
  }

  alarm_name          = "${var.bucket_name}-replication-${each.key}"
  alarm_description   = each.value.description
  namespace           = "AWS/S3"
  metric_name         = each.value.metric
  statistic           = each.value.statistic
  period              = 300
  evaluation_periods  = 1
  threshold           = each.value.threshold
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  actions_enabled     = true
  alarm_actions       = var.alarm_actions
  ok_actions          = var.alarm_actions
  dimensions = {
    SourceBucket      = aws_s3_bucket.archive.id
    DestinationBucket = aws_s3_bucket.replica.id
    RuleId            = "archive-to-backup-region"
  }
  tags = local.tags
}
