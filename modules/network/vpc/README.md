# network/vpc

Uniform VPC for every environment (ADR 0009): public, private and data subnets across 3 AZs, 3 NAT gateways, an internet gateway, gateway and interface endpoints, flow logs, a data-tier NACL and a Transit Gateway attachment.

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| az\_names | Exactly three distinct availability zones (ADR 0009: every VPC is 3-AZ with one NAT per AZ). | `list(string)` | n/a | yes |
| cidr\_block | The VPC /16, allocated in network/cidr-registry.json (never invent one here). | `string` | n/a | yes |
| flow\_log\_bucket\_arn | ARN of the central audit archive bucket (live/shared/log-archive/archive). Flow logs are mandatory. | `string` | n/a | yes |
| name | VPC name prefix, e.g. prod-core or staging. | `string` | n/a | yes |
| transit\_gateway\_id | The shared hub TGW (output of live/shared/network/tgw). Every VPC attaches to it. | `string` | n/a | yes |
| data\_tier\_mesh\_access | Allow the data subnets to talk to OTHER VPCs over the TGW. Off by default: the data-tier NACL then blocks 10.0.0.0/8 outside this VPC in both directions, so sandbox cannot reach prod data subnets even though the route exists. | `bool` | `false` | no |
| gateway\_endpoint\_policy | Optional JSON endpoint policy for the S3/DynamoDB gateway endpoints (null = AWS default allow-all). Use it to stop exfiltration to buckets outside the organization. | `string` | `null` | no |
| interface\_endpoints | Interface endpoint services to create in the private subnets, e.g. ["ssm", "ecr.api", "ecr.dkr", "logs"]. Each costs per AZ per hour: add only what is used. | `list(string)` | `[]` | no |
| tags | n/a | `map(string)` | `{}` | no |
| tgw\_destination\_cidrs | Prefixes routed to the TGW from every route table. The default 10.0.0.0/8 covers the whole registry; it is less specific than each VPC's own /16, so local traffic stays local. | `list(string)` | ```[ "10.0.0.0/8" ]``` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| cidr\_block | n/a |
| data\_route\_table\_id | n/a |
| data\_subnet\_ids | n/a |
| endpoint\_security\_group\_id | n/a |
| nat\_gateway\_ids | n/a |
| private\_route\_table\_ids | n/a |
| private\_subnet\_ids | n/a |
| public\_route\_table\_id | n/a |
| public\_subnet\_ids | n/a |
| tgw\_attachment\_id | n/a |
| tgw\_subnet\_ids | n/a |
| vpc\_arn | n/a |
| vpc\_id | n/a |
<!-- END_TF_DOCS -->
