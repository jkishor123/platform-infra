# baseline

Account-level secure defaults applied to every account: S3 account-wide public-access block, EBS default encryption, IAM password policy and AWS Config recording to the central archive. Regional settings apply to the region of the provider it is instantiated with.

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| account\_alias | IAM account alias (globally unique). Null leaves it unmanaged. | `string` | `null` | no |
| config\_recorder | AWS Config recording to the central archive. Null disables it. delivery\_bucket and kms\_key\_arn come from the log-archive stack. | ```object({ delivery_bucket = string kms_key_arn = optional(string) key_prefix = optional(string, "config") # continuous for prod/PCI, daily for non-prod (cost, ADR 0007) frequency = optional(string, "CONTINUOUS") # IAM and other global resource types are recorded in ONE region only (the home region); set false in any other region record_global_resource_types = optional(bool, true) })``` | `null` | no |
| password\_min\_length | IAM password policy minimum. PCI DSS v4 requires at least 12; IAM users are denied by SCP anyway, this covers any that pre-exist. | `number` | `14` | no |
| tags | n/a | `map(string)` | `{}` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| config\_recorder\_enabled | n/a |
| config\_role\_arn | n/a |
<!-- END_TF_DOCS -->
