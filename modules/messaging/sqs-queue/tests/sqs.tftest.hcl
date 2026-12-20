# Real provider in plan mode with dummy credentials: nothing here calls AWS. The caller identity and region are fixed.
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
  team        = "shop"
  service     = "storefront"
  environment = "sandbox"
  owner       = "shop-team"
  name        = "orders"
}

run "names_are_team_prefixed" {
  command = plan
  assert {
    condition     = aws_sqs_queue.this.name == "shop-storefront-orders-sandbox" && aws_sqs_queue.dlq.name == "shop-storefront-orders-sandbox-dlq"
    error_message = "queue names must be <team>-<service>-<name>-<env> and the DLQ must add -dlq"
  }
}

run "both_queues_are_encrypted_by_default" {
  command = plan
  assert {
    condition     = aws_sqs_queue.this.sqs_managed_sse_enabled == true && aws_sqs_queue.dlq.sqs_managed_sse_enabled == true
    error_message = "SSE-SQS must be on for both queues"
  }
  assert {
    condition     = aws_sqs_queue.this.kms_master_key_id == null && aws_sqs_queue.dlq.kms_master_key_id == null
    error_message = "no CMK without kms_key_arn"
  }
}

run "cmk_is_applied_to_both_queues" {
  command = plan
  variables {
    kms_key_arn = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ab"
  }
  assert {
    condition     = aws_sqs_queue.this.kms_master_key_id == var.kms_key_arn && aws_sqs_queue.dlq.kms_master_key_id == var.kms_key_arn
    error_message = "the key must protect the DLQ too (poison messages hold the same data)"
  }
}

run "pci_requires_a_customer_managed_key" {
  command = plan
  variables {
    data_classification = "pci"
  }
  expect_failures = [aws_sqs_queue.dlq]
}

run "max_receive_count_bounds" {
  command = plan
  variables {
    max_receive_count = 1
  }
  expect_failures = [var.max_receive_count]
}

run "max_receive_count_upper_bound" {
  command = plan
  variables {
    max_receive_count = 21
  }
  expect_failures = [var.max_receive_count]
}

run "dlq_retention_must_cover_main_retention" {
  command = plan
  variables {
    message_retention_seconds     = 1209600
    dlq_message_retention_seconds = 345600
  }
  expect_failures = [var.dlq_message_retention_seconds]
}

run "retention_bounds" {
  command = plan
  variables {
    message_retention_seconds = 30
  }
  expect_failures = [var.message_retention_seconds]
}

run "default_retention_is_four_days_and_dlq_fourteen" {
  command = plan
  assert {
    condition     = aws_sqs_queue.this.message_retention_seconds == 345600 && aws_sqs_queue.dlq.message_retention_seconds == 1209600
    error_message = "defaults: 4 days main, 14 days DLQ"
  }
}

run "queue_policies_deny_plain_http_on_both_queues" {
  command = plan
  assert {
    condition     = alltrue([for k, d in data.aws_iam_policy_document.tls : toset(d.statement[*].sid) == toset(["DenyInsecureTransport"])])
    error_message = "each queue policy must carry the TLS-only deny"
  }
  assert {
    condition     = jsondecode(aws_sqs_queue_policy.this.policy).Statement[0].Effect == "Deny" && jsondecode(aws_sqs_queue_policy.this.policy).Statement[0].Condition.Bool["aws:SecureTransport"] == "false"
    error_message = "main queue policy must deny aws:SecureTransport=false"
  }
  assert {
    condition     = jsondecode(aws_sqs_queue_policy.dlq.policy).Statement[0].Effect == "Deny" && jsondecode(aws_sqs_queue_policy.dlq.policy).Statement[0].Condition.Bool["aws:SecureTransport"] == "false"
    error_message = "DLQ policy must deny aws:SecureTransport=false"
  }
  assert {
    condition     = jsondecode(aws_sqs_queue_policy.this.policy).Statement[0].Resource == "arn:aws:sqs:eu-central-1:111111111111:shop-storefront-orders-sandbox" && jsondecode(aws_sqs_queue_policy.dlq.policy).Statement[0].Resource == "arn:aws:sqs:eu-central-1:111111111111:shop-storefront-orders-sandbox-dlq"
    error_message = "each policy must name its own queue ARN"
  }
}

run "tags_carry_ownership_and_cannot_be_overridden" {
  command = plan
  variables {
    tags = { owner = "someone-else" }
  }
  assert {
    condition     = aws_sqs_queue.this.tags["owner"] == "shop-team" && aws_sqs_queue.dlq.tags["team"] == "shop" && aws_sqs_queue.this.tags["env"] == "sandbox"
    error_message = "team, env and owner tags are set by the module and win over the tags input"
  }
}

run "connection_details_are_published_under_the_convention" {
  command = plan
  assert {
    condition     = toset([for k, p in aws_ssm_parameter.this : p.name]) == toset(["/shop/storefront/sandbox/orders/queue_url", "/shop/storefront/sandbox/orders/queue_arn", "/shop/storefront/sandbox/orders/dlq_url", "/shop/storefront/sandbox/orders/dlq_arn"])
    error_message = "SSM names must follow /<team>/<service>/<env>/<name>/<attribute>"
  }
  assert {
    condition     = alltrue([for k, p in aws_ssm_parameter.this : p.type == "String"])
    error_message = "parameters hold identifiers only (String), never secrets"
  }
}

run "publishing_can_be_switched_off" {
  command = plan
  variables {
    publish_to_ssm = false
  }
  assert {
    condition     = length(aws_ssm_parameter.this) == 0
    error_message = "no parameters when publish_to_ssm=false"
  }
}

run "rejects_reserved_team_and_bad_inputs" {
  command = plan
  variables {
    team        = "security"
    service     = "X"
    environment = "dev"
    owner       = "Bad Owner"
    name        = "Orders"
  }
  expect_failures = [var.team, var.service, var.environment, var.owner, var.name]
}

run "rejects_overlong_queue_name" {
  command = plan
  variables {
    team    = "abcdefghijklmnopqrstuvwxyzabc"
    service = "abcdefghijklmnopqrstuvwxyzabc"
    name    = "abcdefghijklmnopqrstu"
  }
  expect_failures = [aws_sqs_queue.dlq]
}
