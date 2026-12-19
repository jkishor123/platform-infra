# One organization trail for every account and region, created from the delegated-admin (security) account (ADR 0007).
locals {
  tags = merge(var.tags, { "managed-by" = "terraform" })
}

resource "aws_cloudtrail" "org" {
  #checkov:skip=CKV_AWS_252:alerting uses EventBridge rules on CloudTrail events (Phase 3d), not an SNS topic per trail
  #checkov:skip=CKV_AWS_67:Single multi-region trail is enforced by the multi_region_trail argument; the check misreads it for organization trails
  #checkov:skip=CKV2_AWS_10:CloudWatch Logs integration is replaced by EventBridge detection rules (Phase 3d) to avoid a second copy of every event
  name                          = var.trail_name
  s3_bucket_name                = var.archive_bucket_name
  kms_key_id                    = var.archive_kms_key_arn
  is_organization_trail         = true
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_log_file_validation    = true
  enable_logging                = true
  tags                          = local.tags

  # Management events: all of them, read and write.
  advanced_event_selector {
    name = "Management events"
    field_selector {
      field  = "eventCategory"
      equals = ["Management"]
    }
  }

  # Object-level events only for the buckets that matter most (state), to bound cost.
  dynamic "advanced_event_selector" {
    for_each = length(var.data_event_bucket_arns) == 0 ? [] : [1]
    content {
      name = "S3 data events for protected buckets"
      field_selector {
        field  = "eventCategory"
        equals = ["Data"]
      }
      field_selector {
        field  = "resources.type"
        equals = ["AWS::S3::Object"]
      }
      field_selector {
        field       = "resources.ARN"
        starts_with = [for a in var.data_event_bucket_arns : "${a}/"]
      }
    }
  }
}

# ---- Organization Config aggregator ----
data "aws_iam_policy_document" "aggregator_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["config.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "aggregator" {
  count              = var.config_aggregator_enabled ? 1 : 0
  name               = "aws-config-org-aggregator"
  path               = "/service/"
  assume_role_policy = data.aws_iam_policy_document.aggregator_trust.json
  tags               = local.tags
}

resource "aws_iam_role_policy_attachment" "aggregator" {
  count      = var.config_aggregator_enabled ? 1 : 0
  role       = aws_iam_role.aggregator[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSConfigRoleForOrganizations"
}

resource "aws_config_configuration_aggregator" "org" {
  count = var.config_aggregator_enabled ? 1 : 0
  name  = "org-aggregator"
  organization_aggregation_source {
    all_regions = false
    regions     = ["eu-central-1", "eu-west-3"]
    role_arn    = aws_iam_role.aggregator[0].arn
  }
  depends_on = [aws_iam_role_policy_attachment.aggregator]
  tags       = local.tags
}
