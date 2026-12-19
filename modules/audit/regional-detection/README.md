# audit/regional-detection

Per-region detection services in the delegated-admin (security) account: GuardDuty, Security Hub and IAM Access Analyzer. Instantiate once per allowed region.

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| access\_analyzer\_enabled | Organization-level IAM Access Analyzer. Leave on; the switch exists because the emulators cannot create one (docs/spike/SUMMARY.md). | `bool` | `true` | no |
| guardduty\_organization\_enabled | Auto-enable GuardDuty for every organization member. Leave on; the switch exists because Moto does not implement UpdateOrganizationConfiguration. | `bool` | `true` | no |
| guardduty\_s3\_protection | GuardDuty S3 data-event protection for all member accounts. | `bool` | `true` | no |
| securityhub\_enabled | Security Hub with the PCI DSS / foundational standards. Leave on; the switch exists because Moto does not implement UpdateSecurityHubConfiguration (the provider then retries for minutes). | `bool` | `true` | no |
| securityhub\_standards | Security Hub standards to enable in this region (ARN suffix after 'standards/'). PCI DSS v4.0.1 only (plan decision). | `list(string)` | ```[ "aws-foundational-security-best-practices/v/1.0.0", "pci-dss/v/4.0.1" ]``` | no |
| tags | n/a | `map(string)` | `{}` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| guardduty\_detector\_id | n/a |
| region | n/a |
<!-- END_TF_DOCS -->
