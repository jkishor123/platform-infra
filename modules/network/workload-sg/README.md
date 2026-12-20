# network/workload-sg

A security group baseline for a workload (a service, a task, a database tier). **Platform module** (called from a platform stack with a relative path), not yet a catalog module: promoting it means adding it to `CATALOG` in `scripts/check_team_stacks.py` and a changelog (ADR 0012).

```hcl
module "orders_sg" {
  source = "../../../../modules/network/workload-sg"

  name        = "orders-api"
  vpc_id      = module.vpc.vpc_id
  description = "Orders API tasks"
  owner       = "shop-team"
  cost_center = "cc-platform"
  environment = "sandbox"

  ingress_rules = {
    https = { description = "HTTPS from the load balancer", from_port = 8443, to_port = 8443, security_group_ids = [module.alb_sg.id] }
  }
  egress_rules = {
    database = { description = "PostgreSQL to the database group", from_port = 5432, to_port = 5432, security_group_ids = [module.db_sg.id] }
    s3       = { description = "HTTPS to the S3 gateway endpoint", from_port = 443, to_port = 443, prefix_list_ids = [data.aws_prefix_list.s3.id] }
  }
}
```

## Secure defaults (not switchable)

- **No inbound and no outbound traffic** until a rule says so. Terraform removes the "allow all outbound" rule AWS adds to a new group, and this module creates none. There is no "allow all" switch.
- Rules are explicit: one described rule per source or destination, `tcp` or `udp` only, never all protocols, never the whole port range.
- **No `0.0.0.0/0`, no IPv6 `::/0`, nothing wider than /8** in `cidrs`, for ingress and egress. Reach AWS services through VPC endpoint prefix lists or security-group references, partners through their exact CIDR.
- **No SSH (22) or RDP (3389)** ingress, not even inside a range: use SSM Session Manager.
- `pci_scope = true` additionally requires every ingress CIDR to lie inside RFC 1918 space (a precondition on the group): nothing from a public range reaches the CDE directly. This is a plan-time check on what the module is given, not a view of real traffic.
- Required tags always win over caller tags: `owner`, `cost-center`, `env`, `pci-scope`, `managed-by`.
- The group name is a prefix plus a unique suffix with `create_before_destroy`, so a replacement does not cut traffic.

## What it does not do

It does not attach the group to anything, does not look at what other groups, NACLs or routes allow, and cannot stop someone adding a rule to the group by hand (a detective control such as AWS Config `restricted-ssh`/`vpc-sg-open-only-to-authorized-ports` is the second line; not built here). Verified: mocked `terraform test` (every restriction has a failing case, mutation-checked), checkov. Not verified: behaviour on AWS or an emulator (security-group rule enforcement and packet flow are not emulated).

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| cost\_center | Cost center, becomes the `cost-center` tag (same key the account module sets). | `string` | n/a | yes |
| description | What the group protects. Shown in the console; required so a group is never anonymous. | `string` | n/a | yes |
| environment | Environment of the account, becomes the `env` tag. | `string` | n/a | yes |
| name | Security group name prefix (Terraform appends a unique suffix so a replacement can be created before the old group is destroyed). | `string` | n/a | yes |
| owner | Accountable owner (a team alias or mailbox, no personal data). Becomes the `owner` tag used by cost allocation and the tag policy. | `string` | n/a | yes |
| vpc\_id | VPC the group belongs to (output of modules/network/vpc). | `string` | n/a | yes |
| egress\_rules | Allowed outbound traffic, same shape and same restrictions as `ingress_rules` (destinations in `cidrs`, `security_group_ids`, `prefix_list_ids`). Default: NONE, the group blocks all outbound traffic, so a workload must name every dependency (a VPC endpoint prefix list, a database security group, an explicit partner CIDR). There is deliberately no "allow all outbound" switch. | ```map(object({ description = string protocol = optional(string, "tcp") from_port = number to_port = number cidrs = optional(list(string), []) security_group_ids = optional(list(string), []) prefix_list_ids = optional(list(string), []) }))``` | `{}` | no |
| ingress\_rules | Allowed inbound traffic, keyed by a short rule name. Nothing is allowed by default. Each rule needs a description, tcp or udp, a port range (never the whole range, never SSH 22 or RDP 3389: use SSM Session Manager) and at least one source among `cidrs` (IPv4, never wider than /8, never 0.0.0.0/0), `security_group_ids`, `prefix_list_ids`. | ```map(object({ description = string protocol = optional(string, "tcp") from_port = number to_port = number cidrs = optional(list(string), []) security_group_ids = optional(list(string), []) prefix_list_ids = optional(list(string), []) }))``` | `{}` | no |
| pci\_scope | True when the workload is in the cardholder data environment (`pci-scope` tag). Then every ingress CIDR must be private address space (RFC 1918): nothing reaches the CDE directly from a public range. | `bool` | `false` | no |
| tags | Extra tags. The required tags (owner, cost-center, env, pci-scope, managed-by) always win over these. | `map(string)` | `{}` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| arn | Security group ARN. |
| id | Security group id, to attach to the workload. |
| name | Generated security group name (prefix plus unique suffix). |
| tags | Tags applied (including the required owner, cost-center, env, pci-scope). |
<!-- END_TF_DOCS -->
