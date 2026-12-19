# Real provider in plan mode (no credentials needed: nothing here calls AWS); the caller identity is overridden.
provider "aws" {
  region                      = "eu-central-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

provider "aws" {
  alias                       = "replica"
  region                      = "eu-west-3"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

override_data {
  target = data.aws_caller_identity.this
  values = { account_id = "111111111111" }
}

variables {
  bucket_name            = "ztask-audit-archive-111111111111"
  organization_id        = "o-abc1234567"
  management_account_id  = "222222222222"
  trail_owner_account_id = "333333333333"
}

run "bucket_is_write_once_encrypted_and_private" {
  command = plan
  assert {
    condition     = aws_s3_bucket.archive.object_lock_enabled && one(one(aws_s3_bucket_object_lock_configuration.archive.rule).default_retention).mode == "GOVERNANCE" && one(one(aws_s3_bucket_object_lock_configuration.archive.rule).default_retention).days == 395
    error_message = "object lock governance, 395 days"
  }
  assert {
    condition     = one(aws_s3_bucket_versioning.archive.versioning_configuration).status == "Enabled" && one([for r in aws_s3_bucket_server_side_encryption_configuration.archive.rule : one(r.apply_server_side_encryption_by_default).sse_algorithm]) == "aws:kms"
    error_message = "versioned + SSE-KMS"
  }
  assert {
    condition     = alltrue([aws_s3_bucket_public_access_block.archive.block_public_acls, aws_s3_bucket_public_access_block.archive.block_public_policy, aws_s3_bucket_public_access_block.archive.ignore_public_acls, aws_s3_bucket_public_access_block.archive.restrict_public_buckets])
    error_message = "all public access blocked"
  }
  assert {
    condition     = aws_kms_key.archive.enable_key_rotation && one(aws_s3_bucket_ownership_controls.archive.rule).object_ownership == "BucketOwnerEnforced"
    error_message = "key rotation + ACLs disabled"
  }
}

run "lifecycle_keeps_three_months_hot_and_never_expires_before_retention" {
  command = plan
  assert {
    condition     = one([for t in aws_s3_bucket_lifecycle_configuration.archive.rule[0].transition : t.days]) >= 90 && one([for e in aws_s3_bucket_lifecycle_configuration.archive.rule[0].expiration : e.days]) > one(one(aws_s3_bucket_object_lock_configuration.archive.rule).default_retention).days
    error_message = "PCI 10.5.1: 3 months immediately available, 12 months retained; expiry must come after the lock"
  }
}

run "bucket_policy_only_lets_our_org_write_and_only_where_expected" {
  command = plan
  assert {
    condition     = length([for s in jsondecode(data.aws_iam_policy_document.bucket.json).Statement : s if s.Sid == "DenyInsecureTransport" && s.Effect == "Deny"]) == 1
    error_message = "TLS-only deny missing"
  }
  assert {
    condition = alltrue([for s in jsondecode(data.aws_iam_policy_document.bucket.json).Statement :
      s.Effect == "Deny" || !contains(["*"], try(tostring(s.Principal), "x"))
    ])
    error_message = "no Allow statement may use Principal *"
  }
  assert {
    condition = alltrue([for s in jsondecode(data.aws_iam_policy_document.bucket.json).Statement :
      s.Effect == "Deny" || (can(s.Condition.StringLike["aws:SourceArn"]) || can(s.Condition.StringEquals["aws:SourceOrgID"]))
    ])
    error_message = "every Allow must be tied to the org or the trail via a source condition (confused-deputy protection)"
  }
  assert {
    condition     = [for s in jsondecode(data.aws_iam_policy_document.bucket.json).Statement : s if s.Sid == "CloudTrailWrite"][0].Condition.StringLike["aws:SourceArn"] == "arn:aws:cloudtrail:*:333333333333:trail/org-trail"
    error_message = "only the org trail owned by the security account may write trail logs"
  }
  assert {
    condition     = alltrue([for r in [for s in jsondecode(data.aws_iam_policy_document.bucket.json).Statement : s if s.Sid == "CloudTrailWrite"][0].Resource : startswith(r, "arn:aws:s3:::ztask-audit-archive-111111111111/AWSLogs/")])
    error_message = "trail may write only under AWSLogs/"
  }
}

run "retention_bypass_is_break_glass_only_but_pipeline_can_change_the_policy" {
  command = plan
  assert {
    condition     = jsonencode(flatten([[for s in jsondecode(data.aws_iam_policy_document.bucket.json).Statement : s if s.Sid == "DenyRetentionBypassExceptBreakGlass"][0].Condition.ArnNotLike["aws:PrincipalArn"]])) == jsonencode(["arn:aws:iam::*:role/aws-reserved/sso.amazonaws.com/*/AWSReservedSSO_BreakGlass_*"])
    error_message = "retention bypass / object lock / bucket deletion: break-glass only"
  }
  assert {
    condition     = contains([for s in jsondecode(data.aws_iam_policy_document.bucket.json).Statement : s if s.Sid == "DenyRetentionBypassExceptBreakGlass"][0].Action, "s3:BypassGovernanceRetention") && !contains([for s in jsondecode(data.aws_iam_policy_document.bucket.json).Statement : s if s.Sid == "DenyRetentionBypassExceptBreakGlass"][0].Action, "s3:PutBucketPolicy")
    error_message = "policy changes must not sit in the break-glass-only statement"
  }
  assert {
    condition     = jsonencode(flatten([[for s in jsondecode(data.aws_iam_policy_document.bucket.json).Statement : s if s.Sid == "DenyPolicyChangesExceptPipeline"][0].Condition.ArnNotLike["aws:PrincipalArn"]])) == jsonencode(["arn:aws:iam::*:role/aws-reserved/sso.amazonaws.com/*/AWSReservedSSO_BreakGlass_*", "arn:aws:iam::*:role/tf-apply"])
    error_message = "only break-glass and the pipeline role may change the bucket policy"
  }
}

run "key_cannot_be_deleted_or_disabled_except_by_break_glass_or_pipeline" {
  command = plan
  assert {
    condition     = contains([for s in jsondecode(data.aws_iam_policy_document.key.json).Statement : s if s.Sid == "DenyKeyDestructionExceptBreakGlass"][0].Action, "kms:ScheduleKeyDeletion")
    error_message = "key deletion must be denied in the key policy"
  }
}

run "account_based_delivery_and_readers_are_added_only_when_given" {
  command = plan
  variables {
    member_account_ids = ["444444444444"]
    reader_role_arns   = ["arn:aws:iam::333333333333:role/security-investigator"]
  }
  assert {
    condition     = length([for s in jsondecode(data.aws_iam_policy_document.bucket.json).Statement : s if s.Sid == "ConfigAndFlowLogsByAccount"]) == 1 && length([for s in jsondecode(data.aws_iam_policy_document.bucket.json).Statement : s if s.Sid == "ReadersRead"]) == 1 && length([for s in jsondecode(data.aws_iam_policy_document.key.json).Statement : s if s.Sid == "ReadersDecrypt"]) == 1
    error_message = "account-based delivery + reader statements expected"
  }
}

run "rejects_wildcard_reader" {
  command = plan
  variables {
    reader_role_arns = ["arn:aws:iam::333333333333:role/*"]
  }
  expect_failures = [var.reader_role_arns]
}

run "key_policy_has_no_wildcard_principal" {
  command = plan
  assert {
    condition     = alltrue([for s in jsondecode(data.aws_iam_policy_document.key.json).Statement : s.Effect == "Deny" || (try(tostring(s.Principal), "") != "*" && try(tostring(s.Principal.AWS), "") != "*")])
    error_message = "KMS key policy must not Allow a wildcard principal (Deny statements may)"
  }
  assert {
    condition     = alltrue([for s in jsondecode(data.aws_iam_policy_document.key.json).Statement : s.Effect == "Deny" || s.Sid == "AccountAdministration" || s.Sid == "ReadersDecrypt" || can(s.Condition)])
    error_message = "service grants on the key must carry conditions"
  }
}

run "rejects_short_retention" {
  command = plan
  variables {
    retention_days = 180
  }
  expect_failures = [var.retention_days]
}

run "rejects_hot_period_under_three_months" {
  command = plan
  variables {
    hot_days = 30
  }
  expect_failures = [var.hot_days]
}

run "rejects_bad_org_id" {
  command = plan
  variables {
    organization_id = "org-123"
  }
  expect_failures = [var.organization_id]
}

run "replica_in_the_backup_region_is_write_once_with_its_own_key" {
  command = plan
  assert {
    condition     = aws_s3_bucket.replica.bucket == "ztask-audit-archive-111111111111-replica" && aws_s3_bucket.replica.object_lock_enabled && one(one(aws_s3_bucket_object_lock_configuration.replica.rule).default_retention).mode == "GOVERNANCE" && one(one(aws_s3_bucket_object_lock_configuration.replica.rule).default_retention).days == 395
    error_message = "replica: same governance lock and retention as the primary"
  }
  assert {
    condition     = one([for r in aws_s3_bucket_server_side_encryption_configuration.replica.rule : one(r.apply_server_side_encryption_by_default).sse_algorithm]) == "aws:kms" && aws_kms_key.replica.enable_key_rotation && alltrue([aws_s3_bucket_public_access_block.replica.block_public_acls, aws_s3_bucket_public_access_block.replica.block_public_policy, aws_s3_bucket_public_access_block.replica.ignore_public_acls, aws_s3_bucket_public_access_block.replica.restrict_public_buckets])
    error_message = "replica: SSE-KMS with its own rotating key, all public access blocked"
  }
  assert {
    condition     = strcontains(data.aws_iam_policy_document.replica.json, "DenyRetentionBypassExceptBreakGlass") && strcontains(data.aws_iam_policy_document.replica.json, "DenyInsecureTransport") && strcontains(data.aws_iam_policy_document.key_replica.json, "DenyKeyDestructionExceptBreakGlass")
    error_message = "replica bucket and key must carry the same protections as the primary"
  }
}

run "replication_keeps_delete_markers_out_and_publishes_metrics" {
  command = plan
  assert {
    condition     = one(aws_s3_bucket_replication_configuration.archive.rule).delete_marker_replication[0].status == "Disabled" && one(aws_s3_bucket_replication_configuration.archive.rule).status == "Enabled"
    error_message = "a delete in the primary must never remove the backup copy"
  }
  assert {
    condition     = one(one(aws_s3_bucket_replication_configuration.archive.rule).destination).replication_time[0].status == "Enabled" && one(one(aws_s3_bucket_replication_configuration.archive.rule).destination).metrics[0].status == "Enabled" && one(one(aws_s3_bucket_replication_configuration.archive.rule).destination).storage_class == "STANDARD"
    error_message = "RTC and metrics feed the alarms"
  }
  assert {
    condition     = one(one(aws_s3_bucket_replication_configuration.archive.rule).source_selection_criteria).sse_kms_encrypted_objects[0].status == "Enabled"
    error_message = "the archive is SSE-KMS: those objects must be selected for replication"
  }
}

run "replication_role_is_scoped_and_can_read_lock_metadata" {
  command = plan
  override_resource {
    target          = aws_kms_key.archive
    override_during = plan
    values          = { arn = "arn:aws:kms:eu-central-1:111111111111:key/11111111-1111-1111-1111-111111111111" }
  }
  override_resource {
    target          = aws_kms_key.replica
    override_during = plan
    values          = { arn = "arn:aws:kms:eu-west-3:111111111111:key/22222222-2222-2222-2222-222222222222" }
  }
  override_resource {
    target          = aws_s3_bucket.archive
    override_during = plan
    values          = { arn = "arn:aws:s3:::ztask-audit-archive-111111111111" }
  }
  override_resource {
    target          = aws_s3_bucket.replica
    override_during = plan
    values          = { arn = "arn:aws:s3:::ztask-audit-archive-111111111111-replica" }
  }
  assert {
    condition     = strcontains(aws_iam_role.replication.assume_role_policy, "\"aws:SourceAccount\":\"111111111111\"") && strcontains(aws_iam_role.replication.assume_role_policy, "arn:aws:s3:::ztask-audit-archive-111111111111")
    error_message = "only S3, for this account and this bucket, may assume the replication role"
  }
  assert {
    condition     = strcontains(aws_iam_role_policy.replication.policy, "s3:GetObjectRetention") && strcontains(aws_iam_role_policy.replication.policy, "s3:GetObjectLegalHold") && strcontains(aws_iam_role_policy.replication.policy, "s3:ReplicateObject") && strcontains(aws_iam_role_policy.replication.policy, "s3.eu-central-1.amazonaws.com") && strcontains(aws_iam_role_policy.replication.policy, "s3.eu-west-3.amazonaws.com")
    error_message = "decrypt only via S3 in the source region, encrypt only via S3 in the backup region, lock metadata readable"
  }
}

run "access_logs_of_both_buckets_go_to_same_region_log_buckets" {
  command = plan
  assert {
    condition     = aws_s3_bucket.logs.bucket == "ztask-audit-archive-111111111111-logs" && aws_s3_bucket.rlogs.bucket == "ztask-audit-archive-111111111111-rlogs" && aws_s3_bucket_logging.archive[0].target_prefix == "archive/" && aws_s3_bucket_logging.replica[0].target_prefix == "replica/"
    error_message = "primary logs in the primary region, replica logs in the backup region"
  }
  assert {
    condition     = strcontains(data.aws_iam_policy_document.logs.json, "logging.s3.amazonaws.com") && strcontains(data.aws_iam_policy_document.logs.json, "arn:aws:s3:::ztask-audit-archive-111111111111\"") && strcontains(data.aws_iam_policy_document.rlogs.json, "arn:aws:s3:::ztask-audit-archive-111111111111-replica\"") && strcontains(data.aws_iam_policy_document.rlogs.json, "111111111111")
    error_message = "log delivery is restricted to this account and the specific source bucket"
  }
  assert {
    condition     = one([for r in aws_s3_bucket_server_side_encryption_configuration.logs.rule : one(r.apply_server_side_encryption_by_default).sse_algorithm]) == "AES256"
    error_message = "log buckets: SSE-S3 (and no Object Lock resource exists for them) (S3 log delivery rejects KMS/Object Lock targets)"
  }
}

run "replication_alarms_watch_failures_and_latency" {
  command = plan
  override_resource {
    target          = aws_s3_bucket.archive
    override_during = plan
    values          = { id = "ztask-audit-archive-111111111111" }
  }
  override_resource {
    target          = aws_s3_bucket.replica
    override_during = plan
    values          = { id = "ztask-audit-archive-111111111111-replica" }
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.replication["failed"].metric_name == "OperationsFailedReplication" && aws_cloudwatch_metric_alarm.replication["failed"].threshold == 0 && aws_cloudwatch_metric_alarm.replication["slow"].metric_name == "ReplicationLatency" && aws_cloudwatch_metric_alarm.replication["slow"].threshold == 900 && aws_cloudwatch_metric_alarm.replication["failed"].treat_missing_data == "notBreaching"
    error_message = "alarm on any failure and on latency above the 15 minute target"
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.replication["failed"].dimensions["RuleId"] == "archive-to-backup-region" && aws_cloudwatch_metric_alarm.replication["failed"].dimensions["DestinationBucket"] == "ztask-audit-archive-111111111111-replica" && aws_cloudwatch_metric_alarm.replication["failed"].dimensions["SourceBucket"] == "ztask-audit-archive-111111111111"
    error_message = "dimension RuleId must equal the replication rule id or the alarm never fires"
  }
}

run "archive_notifies_eventbridge" {
  command = plan
  assert {
    condition     = aws_s3_bucket_notification.archive.eventbridge && aws_s3_bucket_notification.replica.eventbridge
    error_message = "EventBridge notifications on archive and replica"
  }
}

run "rejects_bucket_names_too_long_for_the_derived_names" {
  command = plan
  variables {
    bucket_name = "ztask-audit-archive-with-a-very-long-name-111111111111-extra"
  }
  expect_failures = [var.bucket_name]
}

run "replica_bucket_policy_cannot_be_rewritten_except_by_break_glass_and_pipeline" {
  command = plan
  assert {
    condition     = length([for s in jsondecode(data.aws_iam_policy_document.replica.json).Statement : s if s.Sid == "DenyPolicyChangesExceptPipeline"]) == 1
    error_message = "the replica needs the same policy-tamper deny as the primary"
  }
}

run "access_logging_can_only_be_switched_off_explicitly" {
  command = plan
  variables {
    access_logging_enabled = false
  }
  assert {
    condition     = length(aws_s3_bucket_logging.archive) == 0 && length(aws_s3_bucket_logging.replica) == 0
    error_message = "the emulator switch removes exactly the two logging configs"
  }
}
