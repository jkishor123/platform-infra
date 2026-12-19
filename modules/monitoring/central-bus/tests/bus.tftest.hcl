mock_provider "aws" {
  mock_resource "aws_cloudwatch_event_bus" {
    defaults = { arn = "arn:aws:events:eu-central-1:111111111111:event-bus/security-alerts" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  organization_id = "o-abcdefghij"
  sns_topic_arn   = "arn:aws:sns:eu-central-1:111111111111:security-alerts-eu-central-1"
}

run "bus_has_one_rule_forwarding_to_the_topic" {
  command = apply
  assert {
    condition     = aws_cloudwatch_event_target.topic.arn == var.sns_topic_arn && aws_cloudwatch_event_target.topic.event_bus_name == "security-alerts" && aws_cloudwatch_event_rule.to_topic.event_bus_name == "security-alerts"
    error_message = "the rule and target live on the central bus and publish to the alert topic"
  }
  assert {
    condition     = output.bus_arn == "arn:aws:events:eu-central-1:111111111111:event-bus/security-alerts"
    error_message = "bus arn is exported for the member-account forwarders"
  }
}

run "rejects_bad_org_id_and_topic" {
  command = plan
  variables {
    organization_id = "not-an-org"
  }
  expect_failures = [var.organization_id]
}

run "rejects_a_non_topic_arn" {
  command = plan
  variables {
    sns_topic_arn = "arn:aws:s3:::bucket"
  }
  expect_failures = [var.sns_topic_arn]
}
