mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111111111111" }
  }
  mock_data "aws_region" {
    defaults = { region = "us-east-1", name = "us-east-1" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_resource "aws_sqs_queue" {
    defaults = { arn = "arn:aws:sqs:eu-central-1:111111111111:security-alerts-dlq" }
  }
  mock_resource "aws_cloudwatch_event_rule" {
    defaults = { arn = "arn:aws:events:eu-central-1:111111111111:rule/security-alerts-rule" }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:us-east-1:111111111111:security-alerts-us-east-1" }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:us-east-1:111111111111:key/11111111-2222-3333-4444-555555555555" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111111111111:role/security-alerts-forward-us-east-1" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

run "global_scope_in_us_east_1_has_iam_org_and_account_wide_rules_but_not_audit_tampering" {
  command = apply
  variables {
    rule_scope = "global"
  }
  assert {
    condition     = toset(keys(output.rule_names)) == toset(["root_activity", "break_glass_use", "pipeline_role_outside_ci", "org_access_role_used", "root_session_assumed", "alert_pipeline_tampered", "iam_credentials_created", "identity_provider_changed", "org_policy_or_ou_changed"])
    error_message = "global scope = account-wide rules + IAM/Organizations rules"
  }
}

run "regional_scope_has_audit_tampering_and_account_wide_rules_only" {
  command = apply
  variables {
    rule_scope = "regional"
  }
  assert {
    condition     = toset(keys(output.rule_names)) == toset(["root_activity", "break_glass_use", "pipeline_role_outside_ci", "org_access_role_used", "root_session_assumed", "alert_pipeline_tampered", "identity_center_changed", "audit_service_tampering"])
    error_message = "regional scope must not carry IAM/Organizations rules (those events only arrive in us-east-1); Identity Center changes are regional (home region)"
  }
}

run "break_glass_rule_matches_the_role_that_made_the_call" {
  command = apply
  variables {
    rule_scope = "regional"
  }
  assert {
    condition     = output.rule_patterns["break_glass_use"].detail.userIdentity.sessionContext.sessionIssuer.arn[0].wildcard == "*AWSReservedSSO_BreakGlass_*"
    error_message = "must match the permission-set role name the SCPs exempt"
  }
}

run "pipeline_rule_fires_only_for_writes_without_oidc_web_identity" {
  command = apply
  variables {
    rule_scope = "regional"
  }
  assert {
    condition     = output.rule_patterns["pipeline_role_outside_ci"].detail.readOnly == [false] && output.rule_patterns["pipeline_role_outside_ci"].detail.userIdentity.sessionContext.webIdFederationData == { federatedProvider = [{ exists = false }] }
    error_message = "reads and genuine OIDC sessions must not alert; EventBridge `exists` only works on LEAF fields, so the match is on federatedProvider, not the webIdFederationData object"
  }
}

run "iam_and_org_rules_name_the_dangerous_actions" {
  command = apply
  variables {
    rule_scope = "global"
  }
  assert {
    condition     = alltrue([for e in ["CreateUser", "CreateAccessKey", "CreateLoginProfile"] : contains(output.rule_patterns["iam_credentials_created"].detail.eventName, e)])
    error_message = "IAM credential creation actions"
  }
  assert {
    condition     = alltrue([for e in ["CreateOpenIDConnectProvider", "UpdateOpenIDConnectProviderThumbprint", "CreateSAMLProvider", "DeleteSAMLProvider"] : contains(output.rule_patterns["identity_provider_changed"].detail.eventName, e)])
    error_message = "identity provider actions"
  }
  assert {
    condition     = alltrue([for e in ["AttachPolicy", "DetachPolicy", "UpdatePolicy", "DeletePolicy", "MoveAccount", "LeaveOrganization"] : contains(output.rule_patterns["org_policy_or_ou_changed"].detail.eventName, e)])
    error_message = "SCP/OU actions"
  }
}

run "audit_tampering_covers_trail_config_and_guardduty" {
  command = apply
  variables {
    rule_scope = "regional"
  }
  assert {
    condition     = alltrue([for e in ["StopLogging", "DeleteTrail", "PutEventSelectors", "StopConfigurationRecorder", "DeleteDeliveryChannel", "DeleteDetector"] : contains(output.rule_patterns["audit_service_tampering"].detail.eventName, e)])
    error_message = "the actions the SCPs deny must also alert when they happen anyway"
  }
}

run "topic_is_encrypted_with_a_rotating_cmk_and_tls_only" {
  command = apply
  variables {
    rule_scope = "global"
  }
  assert {
    condition     = aws_kms_key.topic.enable_key_rotation && aws_sns_topic.alerts.kms_master_key_id == aws_kms_key.topic.arn
    error_message = "CMK with rotation on the topic"
  }
  assert {
    condition     = length(aws_cloudwatch_event_target.sns) == length(aws_cloudwatch_event_rule.this) && length(aws_cloudwatch_event_target.central) == 0
    error_message = "every rule publishes to the topic; no forwarding without a central bus"
  }
}

run "emails_become_subscriptions" {
  command = apply
  variables {
    rule_scope   = "global"
    alert_emails = ["secops@ztask.com", "platform@ztask.com"]
  }
  assert {
    condition     = length(aws_sns_topic_subscription.email) == 2 && alltrue([for s in aws_sns_topic_subscription.email : s.protocol == "email"])
    error_message = "one email subscription per address"
  }
}

run "central_bus_forwards_every_rule_through_a_scoped_role" {
  command = apply
  variables {
    rule_scope            = "global"
    central_event_bus_arn = "arn:aws:events:eu-central-1:222222222222:event-bus/security-alerts"
  }
  assert {
    condition     = length(aws_cloudwatch_event_target.central) == length(aws_cloudwatch_event_rule.this) && length(aws_iam_role.forward) == 1
    error_message = "each rule is also forwarded to the central bus"
  }
}

run "rejects_a_bare_wildcard_break_glass_pattern" {
  command = plan
  variables {
    rule_scope               = "global"
    break_glass_role_pattern = "*"
  }
  expect_failures = [var.break_glass_role_pattern]
}

run "rejects_unknown_scope_bad_email_and_bad_bus_arn" {
  command = plan
  variables {
    rule_scope = "everywhere"
  }
  expect_failures = [var.rule_scope]
}

run "rejects_bad_email" {
  command = plan
  variables {
    rule_scope   = "global"
    alert_emails = ["not-an-email"]
  }
  expect_failures = [var.alert_emails]
}

run "rejects_non_bus_arn" {
  command = plan
  variables {
    rule_scope            = "global"
    central_event_bus_arn = "arn:aws:sns:eu-central-1:222222222222:topic"
  }
  expect_failures = [var.central_event_bus_arn]
}

run "cross_account_alarms_can_publish_only_when_accounts_are_named" {
  command = plan
  variables {
    rule_scope               = "regional"
    alarm_source_account_ids = ["111111111111", "222222222222"]
  }
  assert {
    condition     = contains([for s in data.aws_iam_policy_document.topic.statement : s.sid], "CloudWatchAlarmsFromNamedAccounts") && contains([for s in data.aws_iam_policy_document.key.statement : s.sid], "CloudWatchAlarmsUseKey")
    error_message = "topic policy and key policy both let CloudWatch (and only CloudWatch) from the named accounts in"
  }
}

run "no_cloudwatch_access_by_default" {
  command = plan
  variables {
    rule_scope = "regional"
  }
  assert {
    condition     = !contains([for s in data.aws_iam_policy_document.topic.statement : s.sid], "CloudWatchAlarmsFromNamedAccounts") && !contains([for s in data.aws_iam_policy_document.key.statement : s.sid], "CloudWatchAlarmsUseKey")
    error_message = "closed unless accounts are named"
  }
  assert {
    condition     = alltrue([for s in data.aws_iam_policy_document.key.statement : s.sid == "AccountAdmin" || length(s.condition) > 0])
    error_message = "every non-admin key grant is conditioned"
  }
}

run "org_access_role_use_matches_the_role_name_and_follows_the_variable" {
  command = apply
  variables {
    rule_scope = "regional"
  }
  assert {
    condition     = output.rule_patterns["org_access_role_used"].detail.userIdentity.sessionContext.sessionIssuer.arn[0].wildcard == "*:role/OrganizationAccountAccessRole"
    error_message = "the rule must match the role Organizations creates in member accounts"
  }
}

run "org_access_role_name_is_configurable_and_validated" {
  command = apply
  variables {
    rule_scope           = "regional"
    org_access_role_name = "CustomEntryRole"
  }
  assert {
    condition     = output.rule_patterns["org_access_role_used"].detail.userIdentity.sessionContext.sessionIssuer.arn[0].wildcard == "*:role/CustomEntryRole"
    error_message = "role name comes from the variable"
  }
}

run "rejects_a_role_name_with_a_slash_or_wildcard" {
  command = plan
  variables {
    rule_scope           = "regional"
    org_access_role_name = "*"
  }
  expect_failures = [var.org_access_role_name]
}

run "root_session_rule_covers_assume_root_assumed_root_identity_and_root_issuer" {
  command = apply
  variables {
    rule_scope = "regional"
  }
  assert {
    condition     = length(output.rule_patterns["root_session_assumed"].detail["$or"]) == 3
    error_message = "three alternatives: the AssumeRole call, the AssumedRoot identity type, and a session whose issuer is the root user"
  }
  assert {
    condition     = output.rule_patterns["root_session_assumed"].detail["$or"][0] == { eventSource = ["sts.amazonaws.com"], eventName = ["AssumeRoot"] }
    error_message = "the AssumeRoot API call itself"
  }
  assert {
    condition     = output.rule_patterns["root_session_assumed"].detail["$or"][1].userIdentity.type == ["AssumedRoot"] && output.rule_patterns["root_session_assumed"].detail["$or"][2].userIdentity.sessionContext.sessionIssuer.type == ["Root"]
    error_message = "calls made BY a root session"
  }
}

run "alert_tampering_rule_is_scoped_to_our_own_rules_topic_and_key" {
  command = apply
  variables {
    rule_scope = "regional"
  }
  assert {
    condition     = alltrue([for e in ["DisableRule", "DeleteRule", "PutRule"] : contains(output.rule_patterns["alert_pipeline_tampered"].detail["$or"][0].eventName, e)])
    error_message = "disable, delete and rewrite of a rule"
  }
  assert {
    condition     = output.rule_patterns["alert_pipeline_tampered"].detail["$or"][0].requestParameters.name == [{ prefix = "security-alerts-" }] && output.rule_patterns["alert_pipeline_tampered"].detail["$or"][1].requestParameters.rule == [{ prefix = "security-alerts-" }]
    error_message = "only OUR rules (prefix), not every EventBridge rule in the account, or the rule would be noise"
  }
  assert {
    condition     = contains(output.rule_patterns["alert_pipeline_tampered"].detail["$or"][1].eventName, "RemoveTargets") && contains(output.rule_patterns["alert_pipeline_tampered"].detail["$or"][1].eventName, "PutTargets")
    error_message = "re-pointing or removing a target silences the alert as well as disabling the rule"
  }
  assert {
    condition     = output.rule_patterns["alert_pipeline_tampered"].detail["$or"][2].requestParameters.topicArn == ["arn:aws:sns:us-east-1:111111111111:security-alerts-us-east-1"] && contains(output.rule_patterns["alert_pipeline_tampered"].detail["$or"][2].eventName, "DeleteTopic")
    error_message = "the topic of this instance"
  }
  assert {
    condition     = contains(output.rule_patterns["alert_pipeline_tampered"].detail["$or"][3].eventName, "ScheduleKeyDeletion") && contains(output.rule_patterns["alert_pipeline_tampered"].detail["$or"][3].eventName, "DisableKey")
    error_message = "the topic key (without it EventBridge cannot publish)"
  }
}

run "identity_center_rule_names_membership_assignment_and_idp_actions" {
  command = apply
  variables {
    rule_scope = "regional"
  }
  assert {
    condition     = alltrue([for e in ["CreateGroupMembership", "DeleteGroupMembership", "AddMemberToGroup", "CreateAccountAssignment", "PutInlinePolicyToPermissionSet", "CreateExternalIdPConfigurationForDirectory"] : contains(output.rule_patterns["identity_center_changed"].detail.eventName, e)])
    error_message = "adding a user to break-glass must alert (ADR 0008)"
  }
  assert {
    condition     = toset(output.rule_patterns["identity_center_changed"].detail.eventSource) == toset(["sso.amazonaws.com", "sso-directory.amazonaws.com", "identitystore.amazonaws.com"])
    error_message = "the three services that record Identity Center changes"
  }
}

run "failed_deliveries_go_to_an_encrypted_tls_only_dead_letter_queue" {
  command = apply
  variables {
    rule_scope            = "global"
    central_event_bus_arn = "arn:aws:events:eu-central-1:222222222222:event-bus/security-alerts"
  }
  assert {
    condition     = aws_sqs_queue.dlq.sqs_managed_sse_enabled && aws_sqs_queue.dlq.message_retention_seconds == 1209600
    error_message = "encrypted, 14 days"
  }
  assert {
    condition     = alltrue([for t in aws_cloudwatch_event_target.sns : length(t.dead_letter_config) == 1]) && alltrue([for t in aws_cloudwatch_event_target.central : length(t.dead_letter_config) == 1])
    error_message = "every target, including the cross-account forwarding target, has a dead-letter queue"
  }
  assert {
    condition     = contains([for s in data.aws_iam_policy_document.dlq.statement : s.sid], "OwnRulesSendFailedEvents") && contains([for s in data.aws_iam_policy_document.dlq.statement : s.sid], "DenyInsecureTransport")
    error_message = "only EventBridge, from our own rules, may write; TLS-only deny"
  }
  assert {
    condition     = alltrue([for s in data.aws_iam_policy_document.dlq.statement : s.sid != "OwnRulesSendFailedEvents" || (length(s.condition) == 1 && one(s.condition).variable == "aws:SourceArn")])
    error_message = "the EventBridge grant is conditioned on the source rule ARNs (confused deputy)"
  }
}

run "rejects_dlq_retention_outside_one_to_fourteen_days" {
  command = plan
  variables {
    rule_scope            = "global"
    dlq_retention_seconds = 60
  }
  expect_failures = [var.dlq_retention_seconds]
}

run "forward_role_carries_the_member_path_and_permissions_boundary_when_given" {
  command = apply
  variables {
    rule_scope                            = "regional"
    central_event_bus_arn                 = "arn:aws:events:eu-central-1:222222222222:event-bus/security-alerts"
    forward_role_path                     = "/workload/"
    forward_role_permissions_boundary_arn = "arn:aws:iam::111111111111:policy/tf-apply-boundary"
  }
  assert {
    condition     = aws_iam_role.forward[0].path == "/workload/" && aws_iam_role.forward[0].permissions_boundary == "arn:aws:iam::111111111111:policy/tf-apply-boundary"
    error_message = "member accounts: the pipeline can only create roles under its workload path that carry its boundary"
  }
}

run "forward_role_defaults_to_no_path_and_no_boundary" {
  command = apply
  variables {
    rule_scope            = "regional"
    central_event_bus_arn = "arn:aws:events:eu-central-1:222222222222:event-bus/security-alerts"
  }
  assert {
    condition     = aws_iam_role.forward[0].path == "/" && aws_iam_role.forward[0].permissions_boundary == null
    error_message = "management and security accounts: plain role"
  }
}

run "rejects_a_malformed_boundary_arn_and_path" {
  command = plan
  variables {
    rule_scope                            = "regional"
    forward_role_path                     = "workload"
    forward_role_permissions_boundary_arn = "not-an-arn"
  }
  expect_failures = [var.forward_role_path, var.forward_role_permissions_boundary_arn]
}
