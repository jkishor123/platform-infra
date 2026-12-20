# messaging/sqs-queue

A standard SQS queue with a dead-letter queue, for a product team. Catalog module: teams call it **by git tag** from `live/<env>/<account>/<team>/<stack>/` (ADR 0012, ADR 0014):

```hcl
module "queue" {
  source = "git::https://github.com/jkishor123/platform-infra.git//modules/messaging/sqs-queue?ref=messaging-sqs-queue-v1.0.0"

  team        = "shop"
  service     = "storefront"
  environment = "sandbox"
  owner       = "shop-team"
  name        = "orders"
}
```

## What you get (secure by default, not switchable)

- Queue `<team>-<service>-<name>-<environment>` and `<...>-dlq` (at most 80 characters, validated). Standard queues only (no FIFO).
- Encryption on both queues: **SSE-SQS** unless `kms_key_arn` is set (then SSE-KMS). `data_classification = "pci"` **requires** a customer-managed key (precondition). The key also protects the DLQ, because poison messages hold the same data.
- Dead-letter queue with a redrive policy (`max_receive_count` 2-20, default 5) and a redrive-allow policy so that **only this queue** may use the DLQ.
- Retention: main queue 60 s to 14 days (default 4 days); DLQ default 14 days and never shorter than the main queue (a moved message keeps its original enqueue time).
- Queue policies deny plain HTTP (`aws:SecureTransport = false`) on both queues. The module adds **no Allow statements**: grant `sqs:SendMessage`/`ReceiveMessage` with an identity policy on the producer or consumer.
- Alarm on the DLQ depth in your own stack; this module creates no alarm because notification targets are team-specific.

## Connection details (the platform convention)

With `publish_to_ssm = true` (default) the module writes **non-secret identifiers** to SSM Parameter Store (type `String`):

| Parameter | Value |
|---|---|
| `/<team>/<service>/<environment>/<name>/queue_url` | main queue URL |
| `/<team>/<service>/<environment>/<name>/queue_arn` | main queue ARN |
| `/<team>/<service>/<environment>/<name>/dlq_url` | dead-letter queue URL |
| `/<team>/<service>/<environment>/<name>/dlq_arn` | dead-letter queue ARN |

Convention for every catalog module: `/<team>/<service>/<env>/<resource name>/<attribute>`, lower case, attribute in snake case. Secrets never go to these parameters.

## Tags

The module sets `team`, `service`, `env`, `owner` and `managed-by` on every resource and they cannot be overridden through `tags`. The stack's `_platform.tf` sets the same `team`, `owner` and `managed-by` as provider `default_tags` as a backstop.

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| environment | Environment of the account the stack is deployed to. | `string` | n/a | yes |
| owner | Accountable owner (a team alias or mailbox, no personal data). Becomes the `owner` tag, which the organization tag policy and cost allocation use. | `string` | n/a | yes |
| service | Service the queue belongs to; second segment of the queue name and of the SSM path. | `string` | n/a | yes |
| team | Owning team (the folder name under live/<env>/<account>/). Prefixes every name and is the first segment of the SSM path. | `string` | n/a | yes |
| data\_classification | internal \| confidential \| pci. `pci` requires kms\_key\_arn (customer-managed key); SQS-managed encryption is not accepted for cardholder data. | `string` | `"internal"` | no |
| dlq\_message\_retention\_seconds | How long the dead-letter queue keeps a message. Must be at least message\_retention\_seconds, because the retention clock of a moved message does not restart. | `number` | `1209600` | no |
| kms\_key\_arn | Customer-managed KMS key for both queues. Null uses SQS-managed encryption (SSE-SQS). The key policy must allow producers and consumers; this module does not manage keys. | `string` | `null` | no |
| max\_receive\_count | Receives of one message before it moves to the dead-letter queue. Low enough that a poison message does not loop for long, high enough to ride out transient consumer failures. | `number` | `5` | no |
| message\_retention\_seconds | How long the main queue keeps a message (60 s to 14 days). | `number` | `345600` | no |
| name | Short purpose of the queue (for example orders). Last part of the queue name; also the resource segment of the SSM parameter names. | `string` | `"queue"` | no |
| publish\_to\_ssm | Publish queue URL and ARNs (never secrets) to SSM Parameter Store under /<team>/<service>/<environment>/<name>/<attribute>. | `bool` | `true` | no |
| receive\_wait\_time\_seconds | Long-polling wait of the main queue (0 = short polling). | `number` | `10` | no |
| tags | Extra tags. The module always sets team, service, env, owner and managed-by, and those cannot be overridden. | `map(string)` | `{}` | no |
| visibility\_timeout\_seconds | Visibility timeout of the main queue. Set it to at least six times the consumer's processing time. | `number` | `30` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| dlq\_arn | ARN of the dead-letter queue. Alarm on ApproximateNumberOfMessagesVisible > 0 in the consuming team's own stack. |
| dlq\_url | URL of the dead-letter queue. |
| queue\_arn | ARN of the main queue. Grant access with an identity policy on the producer or consumer; this module attaches no Allow statements. |
| queue\_url | URL of the main queue. |
| ssm\_parameter\_names | Names of the SSM parameters that were published (empty when publish\_to\_ssm is false). |
<!-- END_TF_DOCS -->
