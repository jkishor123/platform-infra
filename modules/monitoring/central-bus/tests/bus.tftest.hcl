mock_provider "aws" {
  mock_resource "aws_cloudwatch_event_bus" {
    defaults = { arn = "arn:aws:events:eu-central-1:111111111111:event-bus/security-alerts" }
  }
  mock_resource "aws_cloudwatch_event_rule" {
    defaults = { arn = "arn:aws:events:eu-central-1:111111111111:rule/security-alerts/security-alerts-to-topic" }
  }
  mock_resource "aws_sqs_queue" {
    defaults = { arn = "arn:aws:sqs:eu-central-1:111111111111:security-alerts-bus-dlq" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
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

run "bus_policy_admits_only_the_forwarder_role_of_organization_members" {
  command = plan
  assert {
    condition     = length(data.aws_iam_policy_document.bus.statement) == 1 && length(one(data.aws_iam_policy_document.bus.statement).condition) == 2
    error_message = "the PutEvents grant carries the organization condition AND the forwarder-role condition"
  }
  assert {
    condition     = contains([for c in one(data.aws_iam_policy_document.bus.statement).condition : c.variable], "aws:PrincipalArn") && contains([for c in one(data.aws_iam_policy_document.bus.statement).condition : c.variable], "aws:PrincipalOrgID")
    error_message = "both aws:PrincipalOrgID and aws:PrincipalArn"
  }
  assert {
    condition     = jsonencode([for c in one(data.aws_iam_policy_document.bus.statement).condition : [c.test, tolist(c.values)] if c.variable == "aws:PrincipalArn"]) == jsonencode([["ArnLike", ["arn:aws:iam::*:role/security-alerts-forward-*", "arn:aws:iam::*:role/workload/security-alerts-forward-*"]]])
    error_message = "ArnLike on the forwarder role name the security-alerts module creates"
  }
}

run "null_pattern_falls_back_to_the_organization_condition_only" {
  command = plan
  variables {
    forwarder_role_name_pattern = null
  }
  assert {
    condition     = length(one(data.aws_iam_policy_document.bus.statement).condition) == 1
    error_message = "null removes the role restriction (documented as the weaker behaviour)"
  }
}

run "rejects_a_bare_wildcard_role_pattern" {
  command = plan
  variables {
    forwarder_role_name_pattern = "*"
  }
  expect_failures = [var.forwarder_role_name_pattern]
}

run "bus_rule_target_has_an_encrypted_dead_letter_queue_writable_only_by_that_rule" {
  command = apply
  assert {
    condition     = aws_cloudwatch_event_target.topic.dead_letter_config[0].arn == aws_sqs_queue.dlq.arn && aws_sqs_queue.dlq.sqs_managed_sse_enabled
    error_message = "failed deliveries to the topic are kept, encrypted"
  }
  assert {
    condition     = jsonencode([for s in data.aws_iam_policy_document.dlq.statement : [one(s.condition).variable, tolist(one(s.condition).values)] if s.sid == "BusRuleSendsFailedEvents"]) == jsonencode([["aws:SourceArn", [aws_cloudwatch_event_rule.to_topic.arn]]])
    error_message = "EventBridge may write only on behalf of the bus rule"
  }
}

run "rejects_a_role_path_without_slashes" {
  command = plan
  variables {
    forwarder_role_paths = ["workload"]
  }
  expect_failures = [var.forwarder_role_paths]
}
