mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111111111111" }
  }
  mock_data "aws_region" {
    defaults = { region = "eu-central-1" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::mock-state" }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:eu-central-1:111111111111:key/11111111-1111-1111-1111-111111111111" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111111111111:role/mock" }
  }
  mock_resource "aws_cloudwatch_metric_alarm" {
    defaults = { arn = "arn:aws:cloudwatch:eu-central-1:111111111111:alarm:mock" }
  }
}
mock_provider "aws" {
  alias = "replica"
  mock_data "aws_region" {
    defaults = { region = "eu-west-3" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::mock-replica" }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:eu-west-3:111111111111:key/22222222-2222-2222-2222-222222222222" }
  }
}

variables {
  name              = "ztask-tfstate-prod-111111111111"
  replica_name      = "ztask-tfstate-prod-111111111111-replica"
  org_id            = "o-abcde12345"
  allowed_org_paths = ["o-abcde12345/r-ab12/ou-ab12-prod0001/*"]
}

run "state_bucket_is_hardened" {
  command = apply
  assert {
    condition     = aws_s3_bucket_versioning.state.versioning_configuration[0].status == "Enabled" && aws_s3_bucket_versioning.replica.versioning_configuration[0].status == "Enabled"
    error_message = "versioning must be enabled on both buckets (required for replication and recovery)"
  }
  assert {
    condition     = aws_s3_bucket_public_access_block.state.block_public_acls && aws_s3_bucket_public_access_block.state.block_public_policy && aws_s3_bucket_public_access_block.state.ignore_public_acls && aws_s3_bucket_public_access_block.state.restrict_public_buckets
    error_message = "all four public access blocks must be on"
  }
  assert {
    condition     = aws_kms_key.state.enable_key_rotation && aws_kms_key.replica.enable_key_rotation
    error_message = "key rotation must be on"
  }
  assert {
    condition     = one(aws_s3_bucket_lifecycle_configuration.state.rule).noncurrent_version_expiration[0].noncurrent_days == 90
    error_message = "old versions kept 90 days"
  }
}

run "policy_denies_insecure_unencrypted_and_outside_org" {
  command = apply
  assert {
    condition     = strcontains(aws_s3_bucket_policy.state.policy, "DenyInsecureTransport") && strcontains(aws_s3_bucket_policy.state.policy, "DenyUnencryptedWrites") && strcontains(aws_s3_bucket_policy.state.policy, "DenyOutsideOrganization")
    error_message = "bucket policy must deny insecure transport, unencrypted writes and non-org principals"
  }
  assert {
    condition     = strcontains(aws_s3_bucket_policy.replica.policy, "DenyInsecureTransport")
    error_message = "replica must also require TLS"
  }
}

run "prod_zone_is_scoped_by_ou_path_and_own_prefix" {
  command = apply
  assert {
    condition     = strcontains(aws_s3_bucket_policy.state.policy, "aws:PrincipalOrgPaths") && strcontains(aws_s3_bucket_policy.state.policy, "ou-ab12-prod0001")
    error_message = "zone must be scoped by OU path"
  }
  assert {
    condition     = strcontains(aws_s3_bucket_policy.state.policy, "accounts/${"$"}{aws:PrincipalAccount}/")
    error_message = "each account must only touch its own prefix via the policy variable"
  }
}

run "control_plane_zone_uses_account_ids" {
  command = apply
  variables {
    allowed_org_paths   = []
    allowed_account_ids = ["111111111111", "222222222222"]
  }
  assert {
    condition     = strcontains(aws_s3_bucket_policy.state.policy, "\"aws:PrincipalAccount\":[\"111111111111\",\"222222222222\"]") && !strcontains(aws_s3_bucket_policy.state.policy, "PrincipalOrgPaths")
    error_message = "control-plane zone must be scoped by explicit account ids"
  }
}

run "replication_goes_to_backup_region_without_delete_markers" {
  command = apply
  assert {
    condition     = one(aws_s3_bucket_replication_configuration.state.rule).delete_marker_replication[0].status == "Disabled"
    error_message = "delete markers must not replicate (deletes stay recoverable)"
  }
  assert {
    condition     = one(aws_s3_bucket_replication_configuration.state.rule).destination[0].bucket == "arn:aws:s3:::mock-replica" && one(aws_s3_bucket_replication_configuration.state.rule).destination[0].encryption_configuration[0].replica_kms_key_id == aws_kms_key.replica.arn
    error_message = "must replicate to the replica bucket with the replica key"
  }
}

run "kms_policy_limits_use_to_s3_in_org" {
  command = apply
  assert {
    condition     = strcontains(aws_kms_key.state.policy, "kms:ViaService") && strcontains(aws_kms_key.state.policy, "s3.eu-central-1.amazonaws.com") && strcontains(aws_kms_key.state.policy, "aws:PrincipalOrgID")
    error_message = "key use must be limited to S3 and the org"
  }
}

run "rejects_zone_without_principals" {
  command = plan
  variables {
    allowed_org_paths   = []
    allowed_account_ids = []
  }
  expect_failures = [check.zone_is_not_open]
}

run "rejects_bad_org_path" {
  command = plan
  variables {
    allowed_org_paths = ["*"]
  }
  expect_failures = [var.allowed_org_paths]
}

run "rejects_short_retention" {
  command = plan
  variables {
    noncurrent_expiration_days = 7
  }
  expect_failures = [var.noncurrent_expiration_days]
}

run "state_versions_are_object_locked_in_both_regions_below_the_expiry_window" {
  command = apply
  assert {
    condition     = aws_s3_bucket.state.object_lock_enabled && aws_s3_bucket.replica.object_lock_enabled
    error_message = "Object Lock is only enabled at creation: both state buckets must be created with it"
  }
  assert {
    condition     = one(aws_s3_bucket_object_lock_configuration.state.rule).default_retention[0].mode == "GOVERNANCE" && one(aws_s3_bucket_object_lock_configuration.state.rule).default_retention[0].days == 30 && one(aws_s3_bucket_object_lock_configuration.replica.rule).default_retention[0].days == 30
    error_message = "governance mode, 30 days on both buckets"
  }
  assert {
    condition     = one(aws_s3_bucket_object_lock_configuration.state.rule).default_retention[0].days < one(aws_s3_bucket_lifecycle_configuration.state.rule).noncurrent_version_expiration[0].noncurrent_days
    error_message = "retention must be shorter than version expiry"
  }
}

run "retention_must_stay_below_version_expiry" {
  command = plan
  variables {
    object_lock_retention_days = 90
  }
  expect_failures = [var.object_lock_retention_days]
}

run "access_logs_go_to_a_same_region_log_bucket_that_accepts_only_s3_log_delivery" {
  command = apply
  assert {
    condition     = aws_s3_bucket_logging.state.target_bucket == aws_s3_bucket.logs.id && aws_s3_bucket_logging.replica.target_bucket == aws_s3_bucket.logs_replica.id && aws_s3_bucket.logs.bucket == "ztask-tfstate-prod-111111111111-logs"
    error_message = "each state bucket logs to its own region's log bucket"
  }
  assert {
    condition     = strcontains(aws_s3_bucket_policy.logs.policy, "logging.s3.amazonaws.com") && strcontains(aws_s3_bucket_policy.logs.policy, "\"aws:SourceAccount\":\"111111111111\"") && strcontains(aws_s3_bucket_policy.logs.policy, "arn:aws:s3:::ztask-tfstate-prod-111111111111\"") && strcontains(aws_s3_bucket_policy.logs.policy, "DenyInsecureTransport")
    error_message = "log delivery limited to this account and this source bucket, TLS only"
  }
  assert {
    condition     = one(aws_s3_bucket_server_side_encryption_configuration.logs.rule).apply_server_side_encryption_by_default[0].sse_algorithm == "AES256" && aws_s3_bucket_public_access_block.logs.block_public_policy && aws_s3_bucket_versioning.logs.versioning_configuration[0].status == "Enabled"
    error_message = "log bucket: SSE-S3 (the only type log delivery supports), no public access, versioned"
  }
  assert {
    condition     = one(aws_s3_bucket_lifecycle_configuration.logs.rule).expiration[0].days == 365
    error_message = "access logs expire after 365 days by default"
  }
}

run "state_buckets_emit_events_to_eventbridge" {
  command = apply
  assert {
    condition     = aws_s3_bucket_notification.state.eventbridge && aws_s3_bucket_notification.replica.eventbridge
    error_message = "EventBridge notifications on both state buckets"
  }
}

run "replication_has_time_control_metrics_and_two_alarms" {
  command = apply
  assert {
    condition     = one(aws_s3_bucket_replication_configuration.state.rule).destination[0].replication_time[0].status == "Enabled" && one(aws_s3_bucket_replication_configuration.state.rule).destination[0].metrics[0].status == "Enabled"
    error_message = "RTC and metrics are what publish the replication CloudWatch metrics"
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.replication["failed"].metric_name == "OperationsFailedReplication" && aws_cloudwatch_metric_alarm.replication["failed"].threshold == 0 && aws_cloudwatch_metric_alarm.replication["failed"].treat_missing_data == "notBreaching" && aws_cloudwatch_metric_alarm.replication["slow"].metric_name == "ReplicationLatency" && aws_cloudwatch_metric_alarm.replication["slow"].threshold == 900
    error_message = "alarm on any failed replication and on latency above the 15 minute target"
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.replication["failed"].dimensions["RuleId"] == "state-to-backup-region" && aws_cloudwatch_metric_alarm.replication["failed"].dimensions["DestinationBucket"] == aws_s3_bucket.replica.id
    error_message = "alarm dimensions must match the replication rule or it will never fire"
  }
}

run "alarm_actions_are_wired_when_given" {
  command = apply
  variables {
    alarm_actions = ["arn:aws:sns:eu-central-1:111111111111:alerts"]
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.replication["failed"].alarm_actions == toset(["arn:aws:sns:eu-central-1:111111111111:alerts"]) || tolist(aws_cloudwatch_metric_alarm.replication["failed"].alarm_actions) == ["arn:aws:sns:eu-central-1:111111111111:alerts"]
    error_message = "alarms notify the given topic"
  }
}

run "replication_role_may_read_lock_metadata_so_locked_objects_replicate" {
  command = apply
  assert {
    condition     = strcontains(aws_iam_role_policy.replication.policy, "s3:GetObjectRetention") && strcontains(aws_iam_role_policy.replication.policy, "s3:GetObjectLegalHold")
    error_message = "replicating Object Lock objects needs the retention and legal-hold reads"
  }
}
