data "aws_caller_identity" "current" {}
data "aws_region" "primary" {}
data "aws_region" "replica" {
  provider = aws.replica
}

locals {
  account_id = data.aws_caller_identity.current.account_id
  # IAM policy variable (must stay literal in the policy document, hence the doubled $).
  own_prefix = "accounts/$${aws:PrincipalAccount}/"

  zone_conditions = concat(
    length(var.allowed_account_ids) > 0 ? [{ StringEquals = { "aws:PrincipalAccount" = var.allowed_account_ids } }] : [],
    length(var.allowed_org_paths) > 0 ? [{ "ForAnyValue:StringLike" = { "aws:PrincipalOrgPaths" = var.allowed_org_paths } }] : [],
  )

  # One Allow statement per zone-condition kind (conditions inside a statement are ANDed, so they cannot be merged).
  object_statements = [for i, c in local.zone_conditions : {
    Sid       = "ZoneObjects${i}"
    Effect    = "Allow"
    Principal = "*"
    Action    = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    Resource  = "arn:aws:s3:::${var.name}/${local.own_prefix}*"
    Condition = merge(c, { StringEquals = merge(try(c.StringEquals, {}), { "aws:PrincipalOrgID" = var.org_id }) })
  }]
  list_statements = [for i, c in local.zone_conditions : {
    Sid       = "ZoneList${i}"
    Effect    = "Allow"
    Principal = "*"
    Action    = "s3:ListBucket"
    Resource  = "arn:aws:s3:::${var.name}"
    Condition = merge(c, {
      StringEquals = merge(try(c.StringEquals, {}), { "aws:PrincipalOrgID" = var.org_id })
      StringLike   = { "s3:prefix" = "${local.own_prefix}*" }
    })
  }]

  bucket_policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      { Sid      = "DenyInsecureTransport", Effect = "Deny", Principal = "*", Action = "s3:*",
        Resource = ["arn:aws:s3:::${var.name}", "arn:aws:s3:::${var.name}/*"],
      Condition = { Bool = { "aws:SecureTransport" = "false" } } },
      { Sid      = "DenyUnencryptedWrites", Effect = "Deny", Principal = "*", Action = "s3:PutObject",
        Resource = "arn:aws:s3:::${var.name}/*",
      Condition = { StringNotEquals = { "s3:x-amz-server-side-encryption" = "aws:kms" } } },
      { Sid      = "DenyOutsideOrganization", Effect = "Deny", Principal = "*", Action = "s3:*",
        Resource = ["arn:aws:s3:::${var.name}", "arn:aws:s3:::${var.name}/*"],
      Condition = { StringNotEquals = { "aws:PrincipalOrgID" = var.org_id }, BoolIfExists = { "aws:PrincipalIsAWSService" = "false" } } },
    ], local.object_statements, local.list_statements)
  })

  replica_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid      = "DenyInsecureTransport", Effect = "Deny", Principal = "*", Action = "s3:*",
        Resource = ["arn:aws:s3:::${var.replica_name}", "arn:aws:s3:::${var.replica_name}/*"],
      Condition = { Bool = { "aws:SecureTransport" = "false" } } },
    ]
  })

  key_policy = { for k, region in { primary = data.aws_region.primary.region, replica = data.aws_region.replica.region } : k => jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      { Sid = "AccountAdminViaIam", Effect = "Allow", Principal = { AWS = "arn:aws:iam::${local.account_id}:root" }, Action = "kms:*", Resource = "*" },
      ], k == "primary" ? [for i, c in local.zone_conditions : {
        Sid       = "ZoneUseViaS3${i}"
        Effect    = "Allow"
        Principal = "*"
        Action    = ["kms:Decrypt", "kms:Encrypt", "kms:GenerateDataKey*", "kms:DescribeKey"]
        Resource  = "*"
        Condition = merge(c, { StringEquals = merge(try(c.StringEquals, {}), { "aws:PrincipalOrgID" = var.org_id, "kms:ViaService" = "s3.${region}.amazonaws.com" }) })
    }] : [])
  }) }
}

# ---------------- primary ----------------
resource "aws_kms_key" "state" {
  description             = "Terraform state ${var.name}"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = local.key_policy["primary"]
  tags                    = var.tags
}

resource "aws_kms_alias" "state" {
  name          = "alias/${var.name}"
  target_key_id = aws_kms_key.state.key_id
}

resource "aws_s3_bucket" "state" {
  bucket = var.name
  tags   = var.tags
  # Object Lock can only be switched on at creation without replacing the bucket (ADR 0011): greenfield buckets get it, existing ones need a migration.
  object_lock_enabled = true
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration {
    status = "Enabled"
  }
}

# Governance lock: nobody can delete or overwrite a state VERSION for object_lock_retention_days, except a principal that is explicitly
# granted s3:BypassGovernanceRetention. Retention is shorter than the version-expiry lifecycle so old versions still age out.
resource "aws_s3_bucket_object_lock_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    default_retention {
      mode = "GOVERNANCE"
      days = var.object_lock_retention_days
    }
  }
  depends_on = [aws_s3_bucket_versioning.state]
}

# Server access logs (who read/wrote which object) go to a bucket in the same region; S3 log delivery cannot use KMS or Object Lock targets.
resource "aws_s3_bucket_logging" "state" {
  bucket        = aws_s3_bucket.state.id
  target_bucket = aws_s3_bucket.logs.id
  target_prefix = "state/"
}

# EventBridge notifications on: lets Phase 3d alerting react to state changes without another bucket change.
resource "aws_s3_bucket_notification" "state" {
  bucket      = aws_s3_bucket.state.id
  eventbridge = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    bucket_key_enabled = true
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.state.arn
    }
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = var.noncurrent_expiration_days
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
  depends_on = [aws_s3_bucket_versioning.state]
}

resource "aws_s3_bucket_policy" "state" {
  bucket     = aws_s3_bucket.state.id
  policy     = local.bucket_policy
  depends_on = [aws_s3_bucket_public_access_block.state]
}

# ---------------- replica (backup region) ----------------
resource "aws_kms_key" "replica" {
  provider                = aws.replica
  description             = "Terraform state replica ${var.replica_name}"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = local.key_policy["replica"]
  tags                    = var.tags
}

resource "aws_kms_alias" "replica" {
  provider      = aws.replica
  name          = "alias/${var.replica_name}"
  target_key_id = aws_kms_key.replica.key_id
}

resource "aws_s3_bucket" "replica" {
  provider            = aws.replica
  bucket              = var.replica_name
  tags                = var.tags
  object_lock_enabled = true
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "replica" {
  provider = aws.replica
  bucket   = aws_s3_bucket.replica.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_object_lock_configuration" "replica" {
  provider = aws.replica
  bucket   = aws_s3_bucket.replica.id
  rule {
    default_retention {
      mode = "GOVERNANCE"
      days = var.object_lock_retention_days
    }
  }
  depends_on = [aws_s3_bucket_versioning.replica]
}

resource "aws_s3_bucket_logging" "replica" {
  provider      = aws.replica
  bucket        = aws_s3_bucket.replica.id
  target_bucket = aws_s3_bucket.logs_replica.id
  target_prefix = "replica/"
}

resource "aws_s3_bucket_notification" "replica" {
  provider    = aws.replica
  bucket      = aws_s3_bucket.replica.id
  eventbridge = true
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

resource "aws_s3_bucket_lifecycle_configuration" "replica" {
  provider = aws.replica
  bucket   = aws_s3_bucket.replica.id
  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = var.noncurrent_expiration_days
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
  depends_on = [aws_s3_bucket_versioning.replica]
}

resource "aws_s3_bucket_policy" "replica" {
  provider   = aws.replica
  bucket     = aws_s3_bucket.replica.id
  policy     = local.replica_policy
  depends_on = [aws_s3_bucket_public_access_block.replica]
}

# ---------------- replication ----------------
resource "aws_iam_role" "replication" {
  name = "${var.name}-replication"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "s3.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = { StringEquals = { "aws:SourceAccount" = local.account_id }, ArnLike = { "aws:SourceArn" = "arn:aws:s3:::${var.name}" } }
    }]
  })
  tags = var.tags
}

resource "aws_iam_role_policy" "replication" {
  name = "replicate-state"
  role = aws_iam_role.replication.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["s3:GetReplicationConfiguration", "s3:ListBucket"], Resource = aws_s3_bucket.state.arn },
      { Effect = "Allow", Action = ["s3:GetObjectVersionForReplication", "s3:GetObjectVersionAcl", "s3:GetObjectVersionTagging", "s3:GetObjectRetention", "s3:GetObjectLegalHold"], Resource = "${aws_s3_bucket.state.arn}/*" },
      { Effect = "Allow", Action = ["s3:ReplicateObject", "s3:ReplicateTags"], Resource = "${aws_s3_bucket.replica.arn}/*" },
      { Effect = "Allow", Action = "kms:Decrypt", Resource = aws_kms_key.state.arn, Condition = { StringLike = { "kms:ViaService" = "s3.${data.aws_region.primary.region}.amazonaws.com" } } },
      { Effect = "Allow", Action = ["kms:Encrypt", "kms:GenerateDataKey"], Resource = aws_kms_key.replica.arn, Condition = { StringLike = { "kms:ViaService" = "s3.${data.aws_region.replica.region}.amazonaws.com" } } },
    ]
  })
}

resource "aws_s3_bucket_replication_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  role   = aws_iam_role.replication.arn

  rule {
    id       = "state-to-backup-region"
    status   = "Enabled"
    priority = 0
    filter {}
    # Deleting an object must stay recoverable from the replica.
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
      # Replication Time Control + metrics: S3 publishes OperationsFailedReplication / ReplicationLatency, which the alarms below watch.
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

  depends_on = [aws_s3_bucket_versioning.state, aws_s3_bucket_versioning.replica]
}

# ---------------- replication alarms ----------------
# Silent replication failure would leave the backup region stale without anyone noticing.
resource "aws_cloudwatch_metric_alarm" "replication" {
  for_each = {
    failed = { metric = "OperationsFailedReplication", statistic = "Sum", threshold = 0, description = "State replication to the backup region is failing" }
    slow   = { metric = "ReplicationLatency", statistic = "Maximum", threshold = 900, description = "State replication is slower than the 15 minute target" }
  }

  alarm_name          = "${var.name}-replication-${each.key}"
  alarm_description   = each.value.description
  namespace           = "AWS/S3"
  metric_name         = each.value.metric
  statistic           = each.value.statistic
  period              = 300
  evaluation_periods  = 1
  threshold           = each.value.threshold
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching" # no objects replicated in the window is not a failure
  actions_enabled     = true
  alarm_actions       = var.alarm_actions
  ok_actions          = var.alarm_actions
  dimensions = {
    SourceBucket      = aws_s3_bucket.state.id
    DestinationBucket = aws_s3_bucket.replica.id
    RuleId            = "state-to-backup-region"
  }
  tags = var.tags
}

# ---------------- access-log buckets (one per region: S3 requires the log bucket in the source bucket's region) ----------------
locals {
  log_delivery_policy = { for k, v in {
    primary = { bucket = "${var.name}-logs", source = "arn:aws:s3:::${var.name}" }
    replica = { bucket = "${var.replica_name}-logs", source = "arn:aws:s3:::${var.replica_name}" }
    } : k => jsonencode({
      Version = "2012-10-17"
      Statement = [
        { Sid      = "DenyInsecureTransport", Effect = "Deny", Principal = "*", Action = "s3:*",
          Resource = ["arn:aws:s3:::${v.bucket}", "arn:aws:s3:::${v.bucket}/*"],
        Condition = { Bool = { "aws:SecureTransport" = "false" } } },
        { Sid      = "AllowS3LogDelivery", Effect = "Allow", Principal = { Service = "logging.s3.amazonaws.com" }, Action = "s3:PutObject",
          Resource = "arn:aws:s3:::${v.bucket}/*",
        Condition = { StringEquals = { "aws:SourceAccount" = local.account_id }, ArnLike = { "aws:SourceArn" = v.source } } },
      ]
  }) }
}

resource "aws_s3_bucket" "logs" {
  #checkov:skip=CKV_AWS_18: this IS the access-log target; logging it onto itself or a further bucket only recurses
  #checkov:skip=CKV_AWS_144: access logs are re-creatable evidence, not state; the replicated copy of the state itself is what matters
  #checkov:skip=CKV_AWS_145: S3 server access log delivery supports SSE-S3 only (KMS and Object Lock targets are rejected by the service)
  #checkov:skip=CKV2_AWS_62: nothing consumes events from a log bucket
  bucket = "${var.name}-logs"
  tags   = var.tags
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket" "logs_replica" {
  #checkov:skip=CKV_AWS_18: this IS the access-log target; logging it onto itself or a further bucket only recurses
  #checkov:skip=CKV_AWS_144: access logs are re-creatable evidence, not state; the replicated copy of the state itself is what matters
  #checkov:skip=CKV_AWS_145: S3 server access log delivery supports SSE-S3 only (KMS and Object Lock targets are rejected by the service)
  #checkov:skip=CKV2_AWS_62: nothing consumes events from a log bucket
  provider = aws.replica
  bucket   = "${var.replica_name}-logs"
  tags     = var.tags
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

resource "aws_s3_bucket_versioning" "logs_replica" {
  provider = aws.replica
  bucket   = aws_s3_bucket.logs_replica.id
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

resource "aws_s3_bucket_server_side_encryption_configuration" "logs_replica" {
  provider = aws.replica
  bucket   = aws_s3_bucket.logs_replica.id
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

resource "aws_s3_bucket_public_access_block" "logs_replica" {
  provider                = aws.replica
  bucket                  = aws_s3_bucket.logs_replica.id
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

resource "aws_s3_bucket_ownership_controls" "logs_replica" {
  provider = aws.replica
  bucket   = aws_s3_bucket.logs_replica.id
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

resource "aws_s3_bucket_lifecycle_configuration" "logs_replica" {
  provider = aws.replica
  bucket   = aws_s3_bucket.logs_replica.id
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
  depends_on = [aws_s3_bucket_versioning.logs_replica]
}

resource "aws_s3_bucket_policy" "logs" {
  bucket     = aws_s3_bucket.logs.id
  policy     = local.log_delivery_policy["primary"]
  depends_on = [aws_s3_bucket_public_access_block.logs]
}

resource "aws_s3_bucket_policy" "logs_replica" {
  provider   = aws.replica
  bucket     = aws_s3_bucket.logs_replica.id
  policy     = local.log_delivery_policy["replica"]
  depends_on = [aws_s3_bucket_public_access_block.logs_replica]
}
