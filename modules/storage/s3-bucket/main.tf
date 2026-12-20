data "aws_caller_identity" "this" {}

locals {
  # Globally unique, team-prefixed. The account id keeps two accounts of the same team from colliding.
  bucket_name = "${var.team}-${var.service}-${var.name}-${var.environment}-${data.aws_caller_identity.this.account_id}"
  bucket_arn  = "arn:aws:s3:::${local.bucket_name}" # built from the name so the policy is known at plan time
  use_kms     = var.kms_key_arn != null
  ssm_prefix  = "/${var.team}/${var.service}/${var.environment}/${var.name}"
  tags = merge(var.tags, {
    team         = var.team
    service      = var.service
    env          = var.environment
    owner        = var.owner
    "managed-by" = "terraform"
  })
}

resource "aws_s3_bucket" "this" {
  #checkov:skip=CKV_AWS_18:Access logging is optional here (access_log_target); a central log bucket is a per-account decision, see docs/EXCEPTIONS.md
  #checkov:skip=CKV_AWS_144:Cross-region replication is a data-resilience decision per bucket, not a default; not offered by this module (docs/EXCEPTIONS.md)
  #checkov:skip=CKV_AWS_145:Default is SSE-S3; kms_key_arn selects SSE-KMS and data_classification=pci requires it (precondition below)
  #checkov:skip=CKV2_AWS_62:Event notifications are consumer-specific and not part of the secure baseline
  bucket        = local.bucket_name
  force_destroy = false # a non-empty bucket can never be destroyed by an apply; there is deliberately no input to change this
  tags          = local.tags

  lifecycle {
    precondition {
      condition     = var.data_classification != "pci" || local.use_kms
      error_message = "data_classification = \"pci\" requires kms_key_arn (customer-managed key); SSE-S3 is not accepted for cardholder data."
    }
    precondition {
      condition     = length(local.bucket_name) <= 63
      error_message = "The bucket name <team>-<service>-<name>-<environment>-<account id> must be at most 63 characters; shorten team, service or name."
    }
    precondition {
      condition     = try(var.access_log_target.bucket_name, "") != local.bucket_name
      error_message = "access_log_target must be a different bucket than this one."
    }
  }
}

resource "aws_s3_bucket_public_access_block" "this" {
  bucket                  = aws_s3_bucket.this.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "this" {
  bucket = aws_s3_bucket.this.id
  rule {
    object_ownership = "BucketOwnerEnforced" # ACLs disabled
  }
}

resource "aws_s3_bucket_versioning" "this" {
  bucket = aws_s3_bucket.this.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  bucket = aws_s3_bucket.this.id
  rule {
    bucket_key_enabled = local.use_kms
    apply_server_side_encryption_by_default {
      sse_algorithm     = local.use_kms ? "aws:kms" : "AES256"
      kms_master_key_id = var.kms_key_arn
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "this" {
  bucket = aws_s3_bucket.this.id
  rule {
    id     = "noncurrent-versions-and-multipart"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = var.noncurrent_version_expiration_days
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = var.abort_incomplete_multipart_days
    }
  }
  depends_on = [aws_s3_bucket_versioning.this]
}

resource "aws_s3_bucket_logging" "this" {
  count         = var.access_log_target == null ? 0 : 1
  bucket        = aws_s3_bucket.this.id
  target_bucket = var.access_log_target.bucket_name
  target_prefix = coalesce(var.access_log_target.prefix, "${local.bucket_name}/")
}

data "aws_iam_policy_document" "this" {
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
  statement {
    sid       = "DenyOutdatedTls"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [local.bucket_arn, "${local.bucket_arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "NumericLessThan"
      variable = "s3:TlsVersion"
      values   = ["1.2"]
    }
  }
}

resource "aws_s3_bucket_policy" "this" {
  bucket     = aws_s3_bucket.this.id
  policy     = data.aws_iam_policy_document.this.json
  depends_on = [aws_s3_bucket_public_access_block.this] # avoids a PutBucketPolicy race with the public-access block
}

resource "aws_ssm_parameter" "bucket_name" {
  #checkov:skip=CKV2_AWS_34:The value is a bucket name, not a secret; consumers read it without KMS permissions. Secrets never go here.
  count = var.publish_to_ssm ? 1 : 0
  name  = "${local.ssm_prefix}/bucket_name"
  type  = "String"
  value = aws_s3_bucket.this.bucket
  tags  = local.tags
}

resource "aws_ssm_parameter" "bucket_arn" {
  #checkov:skip=CKV2_AWS_34:The value is a bucket ARN, not a secret; consumers read it without KMS permissions. Secrets never go here.
  count = var.publish_to_ssm ? 1 : 0
  name  = "${local.ssm_prefix}/bucket_arn"
  type  = "String"
  value = aws_s3_bucket.this.arn
  tags  = local.tags
}
