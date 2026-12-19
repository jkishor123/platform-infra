# Account-level secure defaults. Every account gets this; there is no opt-out switch for the security items.
resource "aws_s3_account_public_access_block" "this" {
  account_id              = data.aws_caller_identity.this.account_id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# REGIONAL setting: applies only in the region of the provider this module is instantiated with. Instantiate the module once
# per allowed region (eu-central-1 and eu-west-3) with a provider alias; set config_recorder.record_global_resource_types=false in the second.
resource "aws_ebs_encryption_by_default" "this" {
  enabled = true
}

resource "aws_iam_account_password_policy" "this" {
  minimum_password_length        = var.password_min_length
  require_lowercase_characters   = true
  require_uppercase_characters   = true
  require_numbers                = true
  require_symbols                = true
  allow_users_to_change_password = true
  max_password_age               = 90
  password_reuse_prevention      = 24 # CIS; PCI DSS v4 8.3.7 needs 4
}

resource "aws_iam_account_alias" "this" {
  count         = var.account_alias == null ? 0 : 1
  account_alias = var.account_alias
}

# ---- AWS Config -> central archive ----
data "aws_caller_identity" "this" {}

data "aws_iam_policy_document" "config_trust" {
  count = var.config_recorder == null ? 0 : 1
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["config.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.this.account_id]
    }
  }
}



resource "aws_iam_role" "config" {
  count              = var.config_recorder == null ? 0 : 1
  name               = "aws-config-recorder"
  path               = "/service/"
  assume_role_policy = data.aws_iam_policy_document.config_trust[0].json
  tags               = merge(var.tags, { "managed-by" = "terraform" })
}

resource "aws_iam_role_policy_attachment" "config" {
  count      = var.config_recorder == null ? 0 : 1
  role       = aws_iam_role.config[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWS_ConfigRole"
}

data "aws_iam_policy_document" "config_delivery" {
  count = var.config_recorder == null ? 0 : 1
  statement {
    sid       = "WriteToArchive"
    actions   = ["s3:PutObject"]
    resources = ["arn:aws:s3:::${var.config_recorder.delivery_bucket}/${var.config_recorder.key_prefix}/AWSLogs/${data.aws_caller_identity.this.account_id}/*"]
  }
  statement {
    sid       = "ReadBucketAcl"
    actions   = ["s3:GetBucketAcl"]
    resources = ["arn:aws:s3:::${var.config_recorder.delivery_bucket}"]
  }
  dynamic "statement" {
    for_each = var.config_recorder.kms_key_arn == null ? [] : [1]
    content {
      sid       = "UseArchiveKey"
      actions   = ["kms:GenerateDataKey", "kms:Encrypt"]
      resources = [var.config_recorder.kms_key_arn]
    }
  }
}

resource "aws_iam_role_policy" "config_delivery" {
  count  = var.config_recorder == null ? 0 : 1
  name   = "deliver-to-archive"
  role   = aws_iam_role.config[0].id
  policy = data.aws_iam_policy_document.config_delivery[0].json
}

resource "aws_config_configuration_recorder" "this" {
  count    = var.config_recorder == null ? 0 : 1
  name     = "default"
  role_arn = aws_iam_role.config[0].arn
  recording_group {
    all_supported                 = true
    include_global_resource_types = var.config_recorder.record_global_resource_types
  }
  recording_mode {
    recording_frequency = var.config_recorder.frequency
  }
}

resource "aws_config_delivery_channel" "this" {
  count          = var.config_recorder == null ? 0 : 1
  name           = "default"
  s3_bucket_name = var.config_recorder.delivery_bucket
  s3_key_prefix  = var.config_recorder.key_prefix
  s3_kms_key_arn = var.config_recorder.kms_key_arn
  depends_on     = [aws_config_configuration_recorder.this]
}

resource "aws_config_configuration_recorder_status" "this" {
  count      = var.config_recorder == null ? 0 : 1
  name       = aws_config_configuration_recorder.this[0].name
  is_enabled = true
  depends_on = [aws_config_delivery_channel.this]
}
