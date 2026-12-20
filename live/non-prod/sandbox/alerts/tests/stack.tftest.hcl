# EVERY provider alias the stack uses must be mocked here. An un-mocked alias falls back to the real provider and real credentials:
# an earlier version of this test did that and created real resources. Run this test only with dummy credentials (see Makefile/README).
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111111111111" }
  }
  mock_data "aws_region" {
    defaults = { region = "eu-central-1", name = "eu-central-1" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_sqs_queue" {
    defaults = { arn = "arn:aws:sqs:eu-central-1:111111111111:security-alerts-dlq" }
  }
  mock_resource "aws_cloudwatch_event_rule" {
    defaults = { arn = "arn:aws:events:eu-central-1:111111111111:rule/security-alerts-rule" }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:eu-central-1:111111111111:security-alerts-eu-central-1" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111111111111:role/workload/security-alerts-forward-eu-central-1" }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:eu-central-1:111111111111:key/11111111-2222-3333-4444-555555555555" }
  }
  mock_resource "aws_cloudwatch_event_bus" {
    defaults = { arn = "arn:aws:events:eu-central-1:111111111111:event-bus/security-alerts" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111111111111" }
  }
  mock_data "aws_region" {
    defaults = { region = "eu-central-1", name = "eu-central-1" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_sqs_queue" {
    defaults = { arn = "arn:aws:sqs:eu-central-1:111111111111:security-alerts-dlq" }
  }
  mock_resource "aws_cloudwatch_event_rule" {
    defaults = { arn = "arn:aws:events:eu-central-1:111111111111:rule/security-alerts-rule" }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:eu-central-1:111111111111:security-alerts-eu-central-1" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111111111111:role/workload/security-alerts-forward-eu-central-1" }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:eu-central-1:111111111111:key/11111111-2222-3333-4444-555555555555" }
  }
  mock_resource "aws_cloudwatch_event_bus" {
    defaults = { arn = "arn:aws:events:eu-central-1:111111111111:event-bus/security-alerts" }
  }
}

mock_provider "aws" {
  alias = "eu_west_3"
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111111111111" }
  }
  mock_data "aws_region" {
    defaults = { region = "eu-central-1", name = "eu-central-1" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_sqs_queue" {
    defaults = { arn = "arn:aws:sqs:eu-central-1:111111111111:security-alerts-dlq" }
  }
  mock_resource "aws_cloudwatch_event_rule" {
    defaults = { arn = "arn:aws:events:eu-central-1:111111111111:rule/security-alerts-rule" }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:eu-central-1:111111111111:security-alerts-eu-central-1" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111111111111:role/workload/security-alerts-forward-eu-central-1" }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:eu-central-1:111111111111:key/11111111-2222-3333-4444-555555555555" }
  }
  mock_resource "aws_cloudwatch_event_bus" {
    defaults = { arn = "arn:aws:events:eu-central-1:111111111111:event-bus/security-alerts" }
  }
}

variables {
  alert_emails          = ["security@ztask.com"]
  central_event_bus_arn = "arn:aws:events:eu-central-1:222222222222:event-bus/security-alerts"
}

run "three_regions_each_forwarding_to_the_central_bus" {
  command = apply
  assert {
    condition     = length(output.topic_arns) == 3
    error_message = "us-east-1 (global events), eu-central-1 and eu-west-3"
  }
  assert {
    condition     = local.bus == "arn:aws:events:eu-central-1:222222222222:event-bus/security-alerts"
    error_message = "all instances forward to the one central bus"
  }
}

run "forwarder_roles_use_the_workload_path_and_the_pipeline_boundary" {
  command = apply
  assert {
    condition     = local.forward_role_path == "/workload/" && local.forward_role_boundary == "arn:aws:iam::111111111111:policy/tf-apply-boundary"
    error_message = "the member pipeline role may only create roles under /workload/ that carry tf-apply-boundary: without both the apply is denied"
  }
  assert {
    condition     = module.alerts_eu_central_1.dlq_arn != "" && module.alerts_eu_west_3.dlq_arn != "" && module.alerts_global[0].dlq_arn != ""
    error_message = "every instance has a dead-letter queue"
  }
}

run "us_east_1_instance_can_be_switched_off_for_accounts_the_region_scp_does_not_exempt" {
  command = apply
  variables {
    enable_us_east_1 = false
  }
  assert {
    condition     = length(output.topic_arns) == 2 && !contains(keys(output.topic_arns), "us-east-1")
    error_message = "only the two allowed workload regions"
  }
}

run "placeholder_bus_is_flagged" {
  command = plan
  variables {
    central_event_bus_arn = null
  }
  expect_failures = [check.central_bus_is_not_a_placeholder]
}
