# network/tgw

Hub Transit Gateway owned by the shared-network account and shared to the organization (ADR 0009). No default association or propagation: each environment has its own route table, so prod and non-prod VPCs never learn each other's routes.

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| flow\_log\_bucket\_arn | Audit archive bucket ARN. TGW flow logs show hub-level flows (who talks to whom across VPCs) that per-VPC flow logs cannot. | `string` | n/a | yes |
| share\_with\_principals | Who may attach VPCs: the organization ARN (arn:aws:organizations::<mgmt>:organization/o-...), OU ARNs, or account ids. Never empty: an unshared TGW cannot connect any other account's VPC. External (non-org) principals are not allowed. | `list(string)` | n/a | yes |
| amazon\_side\_asn | Private ASN for the TGW. Must not clash with any on-prem BGP ASN you attach later. | `number` | `64512` | no |
| attachments | VPC attachments to place in a route table: name -> { attachment\_id, environment }. Empty until the spokes have attached. The environment decides who this VPC can reach (its own environment only). | ```map(object({ attachment_id = string environment = string }))``` | `{}` | no |
| name | n/a | `string` | `"ztask"` | no |
| ram\_share\_enabled | Create the RAM share of the TGW. Leave true: without it no other account can attach a VPC. The switch exists only because Moto cannot read RAM shares (ListResourceSharePermissions). | `bool` | `true` | no |
| route\_table\_environments | One TGW route table per environment. Attachments only see attachments of the same environment. | `list(string)` | ```[ "prod", "non-prod" ]``` | no |
| tags | n/a | `map(string)` | `{}` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| resource\_share\_arn | n/a |
| route\_table\_ids | Environment -> TGW route table id. |
| transit\_gateway\_arn | n/a |
| transit\_gateway\_id | n/a |
<!-- END_TF_DOCS -->
