# finops/cost-controls

Cost controls (ADR 0010): per-account budgets, an organization cost-anomaly monitor, cost-allocation tags and a report-only tag policy.

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| alert\_emails | Recipients of budget and anomaly alerts (max 10). Budgets require at least one. | `list(string)` | n/a | yes |
| budget\_owner\_account\_id | Account that owns the budgets: the management account (budgets filter by linked account). Passed explicitly so it never depends on provider account auto-detection. | `string` | n/a | yes |
| anomaly\_monitor\_enabled | Org-level cost anomaly monitor (by service) and daily email subscription. Keep true; false only for emulators that lack Cost Explorer. | `bool` | `true` | no |
| anomaly\_threshold\_usd | Alert on anomalies whose total impact is at least this many USD. | `number` | `100` | no |
| budgets | Monthly budget per linked account (account name -> id and limit in USD). Used with a LinkedAccount cost filter, so this runs in the management account. | ```map(object({ account_id = string limit_usd = number }))``` | `{}` | no |
| cost\_allocation\_tag\_keys | Tag keys to activate for cost allocation. A key must already exist on some resource/account or AWS rejects it. Empty = none. | `list(string)` | `[]` | no |
| tag\_policy | Organization tag policy (REPORT-ONLY: no enforced\_for, so it flags non-compliance but blocks nothing). Needs TAG\_POLICY in the organization's enabled policy types. | ```object({ enabled = bool root_id = optional(string) tag_keys = optional(list(string), ["owner", "cost-center", "env", "pci-scope"]) policy_id = optional(string, "tag-standards") })``` | ```{ "enabled": false }``` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| anomaly\_monitor\_arn | n/a |
| budget\_names | n/a |
| tag\_policy\_id | n/a |
<!-- END_TF_DOCS -->
