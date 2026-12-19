mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/service/aws-config-org-aggregator" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_cloudtrail" {
    defaults = { arn = "arn:aws:cloudtrail:eu-central-1:123456789012:trail/org-trail" }
  }
}

variables {
  archive_bucket_name = "ztask-audit-archive"
  archive_kms_key_arn = "arn:aws:kms:eu-central-1:111111111111:key/abc"
}

run "trail_covers_org_all_regions_with_validation_and_cmk" {
  command = apply
  assert {
    condition     = aws_cloudtrail.org.is_organization_trail && aws_cloudtrail.org.is_multi_region_trail && aws_cloudtrail.org.enable_log_file_validation && aws_cloudtrail.org.include_global_service_events && aws_cloudtrail.org.enable_logging
    error_message = "org-wide, multi-region, validated, logging"
  }
  assert {
    condition     = aws_cloudtrail.org.kms_key_id == "arn:aws:kms:eu-central-1:111111111111:key/abc" && aws_cloudtrail.org.s3_bucket_name == "ztask-audit-archive"
    error_message = "must write to the archive with its CMK"
  }
}

run "management_events_always_and_data_events_only_when_asked" {
  command = apply
  assert {
    condition     = length(aws_cloudtrail.org.advanced_event_selector) == 1
    error_message = "without protected buckets: only the management selector"
  }
}

run "state_bucket_data_events_scoped_to_given_arns" {
  command = apply
  variables {
    data_event_bucket_arns = ["arn:aws:s3:::ztask-tfstate-prod-1"]
  }
  assert {
    condition     = length(aws_cloudtrail.org.advanced_event_selector) == 2
    error_message = "management + data selector"
  }
  assert {
    condition     = anytrue([for s in aws_cloudtrail.org.advanced_event_selector : anytrue([for f in s.field_selector : f.field == "resources.ARN" && contains(f.starts_with, "arn:aws:s3:::ztask-tfstate-prod-1/")])])
    error_message = "data events limited to the protected bucket's objects"
  }
}

run "aggregator_covers_only_the_two_allowed_regions" {
  command = apply
  assert {
    condition     = !one(aws_config_configuration_aggregator.org[0].organization_aggregation_source).all_regions && length(one(aws_config_configuration_aggregator.org[0].organization_aggregation_source).regions) == 2
    error_message = "aggregate only the two allowed regions"
  }
}

run "aggregator_can_be_disabled" {
  command = apply
  variables {
    config_aggregator_enabled = false
  }
  assert {
    condition     = length(aws_config_configuration_aggregator.org) == 0 && length(aws_iam_role.aggregator) == 0
    error_message = "no aggregator resources when disabled"
  }
}

run "rejects_non_arn_key" {
  command = plan
  variables {
    archive_kms_key_arn = "alias/foo"
  }
  expect_failures = [var.archive_kms_key_arn]
}

run "rejects_non_bucket_arn_for_data_events" {
  command = plan
  variables {
    data_event_bucket_arns = ["my-bucket"]
  }
  expect_failures = [var.data_event_bucket_arns]
}
