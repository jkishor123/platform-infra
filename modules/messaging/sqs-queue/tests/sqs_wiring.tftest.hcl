# Mocked provider, apply mode: computed values (ARNs, URLs) exist, so the wiring between the two queues can be asserted.
mock_provider "aws" {}

override_data {
  target = data.aws_caller_identity.this
  values = { account_id = "111111111111" }
}

override_data {
  target = data.aws_region.this
  values = { region = "eu-central-1" }
}

override_resource {
  target = aws_sqs_queue.this
  values = {
    arn = "arn:aws:sqs:eu-central-1:111111111111:shop-storefront-orders-sandbox"
    url = "https://sqs.eu-central-1.amazonaws.com/111111111111/shop-storefront-orders-sandbox"
    id  = "https://sqs.eu-central-1.amazonaws.com/111111111111/shop-storefront-orders-sandbox"
  }
}

override_resource {
  target = aws_sqs_queue.dlq
  values = {
    arn = "arn:aws:sqs:eu-central-1:111111111111:shop-storefront-orders-sandbox-dlq"
    url = "https://sqs.eu-central-1.amazonaws.com/111111111111/shop-storefront-orders-sandbox-dlq"
    id  = "https://sqs.eu-central-1.amazonaws.com/111111111111/shop-storefront-orders-sandbox-dlq"
  }
}

override_data {
  target = data.aws_iam_policy_document.tls["main"]
  values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
}

override_data {
  target = data.aws_iam_policy_document.tls["dlq"]
  values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
}

variables {
  team        = "shop"
  service     = "storefront"
  environment = "sandbox"
  owner       = "shop-team"
  name        = "orders"
}

run "main_queue_redrives_to_the_dlq" {
  command = apply
  assert {
    condition     = jsondecode(aws_sqs_queue.this.redrive_policy).deadLetterTargetArn == aws_sqs_queue.dlq.arn
    error_message = "the redrive policy must target the dead-letter queue's ARN"
  }
  assert {
    condition     = jsondecode(aws_sqs_queue.this.redrive_policy).maxReceiveCount == 5
    error_message = "default maxReceiveCount must be 5"
  }
}

run "max_receive_count_input_reaches_the_redrive_policy" {
  command = apply
  variables {
    max_receive_count = 3
  }
  assert {
    condition     = jsondecode(aws_sqs_queue.this.redrive_policy).maxReceiveCount == 3
    error_message = "maxReceiveCount must follow the input"
  }
}

run "dlq_accepts_only_the_main_queue" {
  command = apply
  assert {
    condition     = jsondecode(aws_sqs_queue_redrive_allow_policy.dlq.redrive_allow_policy).redrivePermission == "byQueue" && jsondecode(aws_sqs_queue_redrive_allow_policy.dlq.redrive_allow_policy).sourceQueueArns == [aws_sqs_queue.this.arn]
    error_message = "the DLQ redrive-allow policy must list exactly the main queue"
  }
}

run "published_values_match_the_resources" {
  command = apply
  assert {
    condition     = aws_ssm_parameter.this["queue_url"].value == aws_sqs_queue.this.url && aws_ssm_parameter.this["dlq_arn"].value == aws_sqs_queue.dlq.arn && aws_ssm_parameter.this["queue_arn"].value == aws_sqs_queue.this.arn && aws_ssm_parameter.this["dlq_url"].value == aws_sqs_queue.dlq.url
    error_message = "each SSM parameter must carry the matching queue attribute"
  }
}
