# Real provider in plan mode with dummy credentials: nothing here calls AWS. The caller identity is overridden.
provider "aws" {
  region                      = "eu-central-1"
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
  team        = "payments"
  service     = "checkout"
  environment = "sandbox"
  owner       = "payments-team"
  name        = "uploads"
}

run "name_is_team_prefixed_and_account_scoped" {
  command = plan
  assert {
    condition     = aws_s3_bucket.this.bucket == "payments-checkout-uploads-sandbox-111111111111"
    error_message = "bucket name must be <team>-<service>-<name>-<env>-<account>"
  }
  assert {
    condition     = aws_s3_bucket.this.force_destroy == false
    error_message = "force_destroy must be false"
  }
}

run "public_access_blocked_and_acls_disabled" {
  command = plan
  assert {
    condition     = alltrue([aws_s3_bucket_public_access_block.this.block_public_acls, aws_s3_bucket_public_access_block.this.block_public_policy, aws_s3_bucket_public_access_block.this.ignore_public_acls, aws_s3_bucket_public_access_block.this.restrict_public_buckets])
    error_message = "all four public-access-block settings must be true"
  }
  assert {
    condition     = one(aws_s3_bucket_ownership_controls.this.rule).object_ownership == "BucketOwnerEnforced"
    error_message = "ACLs must be disabled (BucketOwnerEnforced)"
  }
}

run "versioning_is_on" {
  command = plan
  assert {
    condition     = one(aws_s3_bucket_versioning.this.versioning_configuration).status == "Enabled"
    error_message = "versioning must be Enabled"
  }
}

run "default_encryption_is_sse_s3" {
  command = plan
  assert {
    condition     = one([for r in aws_s3_bucket_server_side_encryption_configuration.this.rule : one(r.apply_server_side_encryption_by_default).sse_algorithm]) == "AES256"
    error_message = "without a key the default is SSE-S3 (AES256)"
  }
}

run "cmk_selects_sse_kms_with_bucket_key" {
  command = plan
  variables {
    kms_key_arn = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ab"
  }
  assert {
    condition     = one([for r in aws_s3_bucket_server_side_encryption_configuration.this.rule : one(r.apply_server_side_encryption_by_default).sse_algorithm]) == "aws:kms"
    error_message = "a key selects aws:kms"
  }
  assert {
    condition     = one([for r in aws_s3_bucket_server_side_encryption_configuration.this.rule : r.bucket_key_enabled]) == true
    error_message = "S3 Bucket Keys must be on with SSE-KMS (request cost)"
  }
}

run "pci_requires_a_customer_managed_key" {
  command = plan
  variables {
    data_classification = "pci"
  }
  expect_failures = [aws_s3_bucket.this]
}

run "pci_with_a_key_is_accepted" {
  command = plan
  variables {
    data_classification = "pci"
    kms_key_arn         = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ab"
  }
}

run "policy_denies_plain_http_and_old_tls_for_everyone" {
  command = plan
  assert {
    condition     = toset(data.aws_iam_policy_document.this.statement[*].sid) == toset(["DenyInsecureTransport", "DenyOutdatedTls"])
    error_message = "both deny statements must exist"
  }
  assert {
    condition     = alltrue([for s in jsondecode(aws_s3_bucket_policy.this.policy).Statement : s.Effect == "Deny"])
    error_message = "the bucket policy must contain only Deny statements (no Allow is attached by the module)"
  }
  assert {
    condition     = [for s in jsondecode(aws_s3_bucket_policy.this.policy).Statement : s if s.Sid == "DenyInsecureTransport"][0].Condition.Bool["aws:SecureTransport"] == "false"
    error_message = "TLS-only condition must be aws:SecureTransport = false"
  }
  assert {
    condition     = [for s in jsondecode(aws_s3_bucket_policy.this.policy).Statement : s if s.Sid == "DenyOutdatedTls"][0].Condition.NumericLessThan["s3:TlsVersion"] == "1.2"
    error_message = "minimum TLS must be 1.2"
  }
}

run "lifecycle_expires_noncurrent_versions_and_aborts_multipart" {
  command = plan
  variables {
    noncurrent_version_expiration_days = 30
  }
  assert {
    condition     = one(aws_s3_bucket_lifecycle_configuration.this.rule[0].noncurrent_version_expiration).noncurrent_days == 30
    error_message = "noncurrent version expiry must follow the input"
  }
  assert {
    condition     = one(aws_s3_bucket_lifecycle_configuration.this.rule[0].abort_incomplete_multipart_upload).days_after_initiation == 7
    error_message = "incomplete multipart uploads must be aborted"
  }
}

run "access_logging_is_optional" {
  command = plan
  assert {
    condition     = length(aws_s3_bucket_logging.this) == 0
    error_message = "no logging resource without a target"
  }
}

run "access_logging_target_is_used" {
  command = plan
  variables {
    access_log_target = { bucket_name = "central-logs-111111111111" }
  }
  assert {
    condition     = aws_s3_bucket_logging.this[0].target_bucket == "central-logs-111111111111" && aws_s3_bucket_logging.this[0].target_prefix == "payments-checkout-uploads-sandbox-111111111111/"
    error_message = "logging must target the given bucket with a per-bucket prefix"
  }
}

run "logging_into_itself_is_rejected" {
  command = plan
  variables {
    access_log_target = { bucket_name = "payments-checkout-uploads-sandbox-111111111111" }
  }
  expect_failures = [aws_s3_bucket.this]
}

run "tags_carry_ownership_and_cannot_be_overridden" {
  command = plan
  variables {
    tags = { owner = "someone-else", extra = "x" }
  }
  assert {
    condition     = aws_s3_bucket.this.tags["owner"] == "payments-team" && aws_s3_bucket.this.tags["team"] == "payments" && aws_s3_bucket.this.tags["env"] == "sandbox" && aws_s3_bucket.this.tags["service"] == "checkout" && aws_s3_bucket.this.tags["extra"] == "x"
    error_message = "team, service, env and owner tags are set by the module and win over the tags input"
  }
}

run "connection_details_are_published_under_the_convention" {
  command = plan
  assert {
    condition     = toset([for p in [aws_ssm_parameter.bucket_name[0], aws_ssm_parameter.bucket_arn[0]] : p.name]) == toset(["/payments/checkout/sandbox/uploads/bucket_name", "/payments/checkout/sandbox/uploads/bucket_arn"])
    error_message = "SSM names must follow /<team>/<service>/<env>/<name>/<attribute>"
  }
  assert {
    condition     = aws_ssm_parameter.bucket_name[0].type == "String" && aws_ssm_parameter.bucket_arn[0].type == "String"
    error_message = "parameters hold identifiers only (String), never secrets"
  }
}

run "publishing_can_be_switched_off" {
  command = plan
  variables {
    publish_to_ssm = false
  }
  assert {
    condition     = length(aws_ssm_parameter.bucket_name) == 0 && length(aws_ssm_parameter.bucket_arn) == 0
    error_message = "no parameters when publish_to_ssm=false"
  }
}

run "rejects_reserved_team_name" {
  command = plan
  variables {
    team = "network"
  }
  expect_failures = [var.team]
}

run "rejects_bad_team_service_environment_owner_and_name" {
  command = plan
  variables {
    team        = "Payments"
    service     = "x"
    environment = "dev"
    owner       = "Bad Owner"
    name        = "Uploads"
  }
  expect_failures = [var.team, var.service, var.environment, var.owner, var.name]
}

run "rejects_kms_alias_and_bad_retention" {
  command = plan
  variables {
    kms_key_arn                        = "arn:aws:kms:eu-central-1:111111111111:alias/mine"
    noncurrent_version_expiration_days = 1
    abort_incomplete_multipart_days    = 0
  }
  expect_failures = [var.kms_key_arn, var.noncurrent_version_expiration_days, var.abort_incomplete_multipart_days]
}

run "rejects_overlong_bucket_name" {
  command = plan
  variables {
    team    = "abcdefghijklmnopqrstuvwxyzabc"
    service = "abcdefghijklmnopqrstuvwxyzabc"
  }
  expect_failures = [aws_s3_bucket.this]
}
