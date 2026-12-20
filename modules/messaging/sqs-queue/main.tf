data "aws_caller_identity" "this" {}
data "aws_region" "this" {}

locals {
  queue_name = "${var.team}-${var.service}-${var.name}-${var.environment}"
  dlq_name   = "${local.queue_name}-dlq"
  # ARNs are built from the names so the queue policies and redrive documents are known at plan time.
  queue_arn  = "arn:aws:sqs:${data.aws_region.this.region}:${data.aws_caller_identity.this.account_id}:${local.queue_name}"
  dlq_arn    = "arn:aws:sqs:${data.aws_region.this.region}:${data.aws_caller_identity.this.account_id}:${local.dlq_name}"
  use_kms    = var.kms_key_arn != null
  ssm_prefix = "/${var.team}/${var.service}/${var.environment}/${var.name}"
  tags = merge(var.tags, {
    team         = var.team
    service      = var.service
    env          = var.environment
    owner        = var.owner
    "managed-by" = "terraform"
  })
}

resource "aws_sqs_queue" "dlq" {
  #checkov:skip=CKV2_AWS_73:SSE-SQS (sqs_managed_sse_enabled) is the default; a customer-managed key is selected with kms_key_arn and required for data_classification=pci
  name                              = local.dlq_name
  message_retention_seconds         = var.dlq_message_retention_seconds
  sqs_managed_sse_enabled           = local.use_kms ? null : true
  kms_master_key_id                 = var.kms_key_arn
  kms_data_key_reuse_period_seconds = local.use_kms ? 300 : null
  tags                              = local.tags

  lifecycle {
    precondition {
      condition     = var.data_classification != "pci" || local.use_kms
      error_message = "data_classification = \"pci\" requires kms_key_arn (customer-managed key); SQS-managed encryption is not accepted for cardholder data."
    }
    precondition {
      condition     = length(local.dlq_name) <= 80
      error_message = "The queue name <team>-<service>-<name>-<environment>-dlq must be at most 80 characters; shorten team, service or name."
    }
  }
}

resource "aws_sqs_queue" "this" {
  #checkov:skip=CKV2_AWS_73:SSE-SQS (sqs_managed_sse_enabled) is the default; a customer-managed key is selected with kms_key_arn and required for data_classification=pci
  name                              = local.queue_name
  message_retention_seconds         = var.message_retention_seconds
  visibility_timeout_seconds        = var.visibility_timeout_seconds
  receive_wait_time_seconds         = var.receive_wait_time_seconds
  sqs_managed_sse_enabled           = local.use_kms ? null : true
  kms_master_key_id                 = var.kms_key_arn
  kms_data_key_reuse_period_seconds = local.use_kms ? 300 : null
  tags                              = local.tags
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.max_receive_count
  })
}

# Only the main queue may use the DLQ as its dead-letter target.
resource "aws_sqs_queue_redrive_allow_policy" "dlq" {
  queue_url = aws_sqs_queue.dlq.id
  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue"
    sourceQueueArns   = [aws_sqs_queue.this.arn]
  })
}

data "aws_iam_policy_document" "tls" {
  for_each = { main = local.queue_arn, dlq = local.dlq_arn }
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["sqs:*"]
    resources = [each.value]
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
}

resource "aws_sqs_queue_policy" "this" {
  queue_url = aws_sqs_queue.this.id
  policy    = data.aws_iam_policy_document.tls["main"].json
}

resource "aws_sqs_queue_policy" "dlq" {
  queue_url = aws_sqs_queue.dlq.id
  policy    = data.aws_iam_policy_document.tls["dlq"].json
}

resource "aws_ssm_parameter" "this" {
  #checkov:skip=CKV2_AWS_34:Values are queue URLs and ARNs, not secrets; consumers read them without KMS permissions. Secrets never go here.
  for_each = var.publish_to_ssm ? {
    queue_url = aws_sqs_queue.this.url
    queue_arn = aws_sqs_queue.this.arn
    dlq_url   = aws_sqs_queue.dlq.url
    dlq_arn   = aws_sqs_queue.dlq.arn
  } : {}
  name  = "${local.ssm_prefix}/${each.key}"
  type  = "String"
  value = each.value
  tags  = local.tags
}
