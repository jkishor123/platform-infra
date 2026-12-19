mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/service/aws-config-recorder" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

run "secure_defaults_are_always_on" {
  command = apply
  assert {
    condition = alltrue([
      aws_s3_account_public_access_block.this.block_public_acls,
      aws_s3_account_public_access_block.this.block_public_policy,
      aws_s3_account_public_access_block.this.ignore_public_acls,
      aws_s3_account_public_access_block.this.restrict_public_buckets,
    ])
    error_message = "S3 account public access block must block everything"
  }
  assert {
    condition     = aws_ebs_encryption_by_default.this.enabled
    error_message = "EBS default encryption must be on"
  }
  assert {
    condition     = aws_iam_account_password_policy.this.minimum_password_length >= 12 && aws_iam_account_password_policy.this.require_symbols
    error_message = "password policy too weak for PCI DSS v4"
  }
}

run "no_config_or_alias_unless_asked" {
  command = apply
  assert {
    condition     = length(aws_config_configuration_recorder.this) == 0 && length(aws_iam_account_alias.this) == 0 && output.config_recorder_enabled == false
    error_message = "optional pieces must default to off"
  }
}

run "config_recorder_wires_role_channel_and_status" {
  command = apply
  variables {
    config_recorder = { delivery_bucket = "org-archive", kms_key_arn = "arn:aws:kms:eu-central-1:123456789012:key/abc", frequency = "DAILY" }
  }
  assert {
    condition     = aws_config_configuration_recorder.this[0].recording_mode[0].recording_frequency == "DAILY" && aws_config_delivery_channel.this[0].s3_bucket_name == "org-archive" && aws_config_configuration_recorder_status.this[0].is_enabled
    error_message = "recorder, delivery channel and status must be wired and enabled"
  }
  assert {
    condition     = aws_config_configuration_recorder.this[0].recording_group[0].all_supported && aws_config_configuration_recorder.this[0].recording_group[0].include_global_resource_types
    error_message = "record everything, including global types in the home region"
  }
}

run "rejects_weak_password_length" {
  command = plan
  variables {
    password_min_length = 8
  }
  expect_failures = [var.password_min_length]
}

run "rejects_bad_alias" {
  command = plan
  variables {
    account_alias = "-Bad_Alias"
  }
  expect_failures = [var.account_alias]
}

run "rejects_bad_frequency" {
  command = plan
  variables {
    config_recorder = { delivery_bucket = "b", frequency = "HOURLY" }
  }
  expect_failures = [var.config_recorder]
}

run "second_region_can_skip_global_types" {
  command = apply
  variables {
    config_recorder = { delivery_bucket = "org-archive", record_global_resource_types = false }
  }
  assert {
    condition     = !aws_config_configuration_recorder.this[0].recording_group[0].include_global_resource_types
    error_message = "extra regions must not record global types again"
  }
}

run "password_reuse_prevention_is_maximal" {
  command = apply
  assert {
    condition     = aws_iam_account_password_policy.this.password_reuse_prevention == 24
    error_message = "remember 24 passwords"
  }
}
