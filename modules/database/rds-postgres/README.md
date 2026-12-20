# database/rds-postgres

A private, encrypted PostgreSQL instance for a product team. Catalog module (ADR 0012, ADR 0014, ADR 0015): teams call it **by git tag** from `live/<env>/<account>/<team>/<stack>/`:

```hcl
module "orders_db" {
  source = "git::https://github.com/jkishor123/platform-infra.git//modules/database/rds-postgres?ref=database-rds-postgres-v1.0.0"

  team                       = "shop"
  service                    = "storefront"
  environment                = "sandbox"
  owner                      = "shop-team"
  name                       = "orders"
  vpc_id                     = "vpc-0123456789abcdef0"
  subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"] # data-tier subnets
  allowed_security_group_ids = ["sg-0123456789abcdef0"]                              # the application's group
}
```

## What you get (secure by default, not switchable)

- Identifier `<team>-<service>-<name>-<environment>` (at most 63 characters). **Never publicly accessible** (not an input), storage always encrypted (AWS-managed key, or `kms_key_arn`; **`data_classification = "pci"` requires a customer-managed key**).
- **The master password is created and rotated by RDS in Secrets Manager** (`manage_master_user_password`); it is never an input, never in Terraform variables, never in an output or SSM parameter. Read it at runtime with `secretsmanager:GetSecretValue` on `master_secret_arn`. **IAM database authentication is on.**
- TLS only (`rds.force_ssl = 1` in the parameter group), connection and disconnection logging, `postgresql` and `upgrade` logs exported to CloudWatch Logs with a bounded retention (default 365 days), Performance Insights on, automatic minor-version upgrades.
- Backups 14 days by default (7 to 35; **pci needs at least 14**), a final snapshot is always taken, **deletion protection on** (it can be turned off outside prod and pci), snapshots carry the tags. **Multi-AZ is the default in prod** and required in prod and for pci (preconditions).
- Network: a dedicated security group with ingress on 5432 **only from the security groups you list**, no CIDR rules and no egress rule.
- Storage is gp3 with autoscaling up to `max_allocated_storage_gb`.

## Connection details (the platform convention)

With `publish_to_ssm = true` (default) the module writes **non-secret identifiers** to SSM Parameter Store (type `String`): `/<team>/<service>/<environment>/<name>/` plus `endpoint`, `port`, `db_name`, `instance_arn`, `master_secret_arn`. The secret's ARN is an identifier; its value stays in Secrets Manager.

## Not provided

Read replicas, snapshot restore, Enhanced Monitoring (it needs an IAM role, and the pipeline may create roles only below the workload path with the boundary; Performance Insights is used instead), public access, custom parameter groups and extensions, cross-region backups. Ask the platform team for a new module version rather than working around the module.

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| environment | Environment of the account the stack is deployed to. `prod` forces Multi-AZ and deletion protection. | `string` | n/a | yes |
| owner | Accountable owner (a team alias or mailbox, no personal data). Becomes the `owner` tag. | `string` | n/a | yes |
| service | Service the database belongs to; second segment of the identifier and of the SSM path. | `string` | n/a | yes |
| subnet\_ids | Private (data-tier) subnets for the DB subnet group, in at least two availability zones. The instance is never publicly accessible, whatever the subnets. | `list(string)` | n/a | yes |
| team | Owning team (the folder name under live/<env>/<account>/). Prefixes every name and is the first segment of the SSM path. | `string` | n/a | yes |
| vpc\_id | VPC the database lives in. | `string` | n/a | yes |
| allocated\_storage\_gb | Initial storage in GiB (gp3). | `number` | `20` | no |
| allowed\_security\_group\_ids | Security groups (for example the application's) that may connect on the database port. The module creates no CIDR rules and no egress rule; with an empty list nothing can connect. | `list(string)` | `[]` | no |
| backup\_retention\_days | Automated backup retention (7 to 35 days). pci requires at least 14. | `number` | `14` | no |
| data\_classification | internal \| confidential \| pci. `pci` requires kms\_key\_arn (customer-managed key), backups of at least 14 days, Multi-AZ and deletion protection. | `string` | `"internal"` | no |
| database\_name | Name of the initial database. | `string` | `"app"` | no |
| deletion\_protection | Block deletion of the instance. Must stay true in prod and for pci (precondition); non-production databases may turn it off to be removed by a reviewed change. A final snapshot is always taken. | `bool` | `true` | no |
| engine\_major\_version | PostgreSQL major version. AWS picks the current minor version; minor upgrades are automatic (auto\_minor\_version\_upgrade). The parameter-group family is derived from it. | `string` | `"16"` | no |
| instance\_class | DB instance class. | `string` | `"db.t4g.small"` | no |
| kms\_key\_arn | Customer-managed KMS key for storage, Performance Insights and the master-user secret. Null uses the AWS-managed aws/rds and aws/secretsmanager keys (still encrypted). The key policy must allow RDS and Secrets Manager; this module does not manage keys. Required for data\_classification = pci. | `string` | `null` | no |
| log\_retention\_days | Retention of the exported PostgreSQL logs in CloudWatch Logs (RDS creates the log groups itself). | `number` | `365` | no |
| master\_username | Master user name. The password is generated and rotated by RDS in Secrets Manager (manage\_master\_user\_password); it never passes through Terraform variables or state inputs. | `string` | `"dbadmin"` | no |
| max\_allocated\_storage\_gb | Upper bound for storage autoscaling in GiB (a full disk is an outage). Must be greater than allocated\_storage\_gb. | `number` | `100` | no |
| multi\_az | Standby in a second availability zone. Null means: true in prod, false elsewhere. Prod and pci databases must be Multi-AZ (precondition). | `bool` | `null` | no |
| name | Short purpose of the database (for example orders). Last part of the identifier; also the resource segment of the SSM parameter names. | `string` | `"db"` | no |
| publish\_to\_ssm | Publish connection details (endpoint, port, database name, instance ARN and the ARN of the master secret; NEVER the password) to SSM Parameter Store under /<team>/<service>/<environment>/<name>/<attribute>. | `bool` | `true` | no |
| tags | Extra tags. The module always sets team, service, env, owner and managed-by, and those cannot be overridden. | `map(string)` | `{}` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| database\_name | Name of the initial database. |
| endpoint | DNS name of the instance (no port). Connect with TLS (rds.force\_ssl is on) and IAM authentication or the master secret. |
| instance\_arn | ARN of the DB instance. For IAM authentication grant rds-db:connect on the matching rds-db ARN (resource id), in the consumer's own identity policy. |
| master\_secret\_arn | ARN (an identifier, not the password) of the Secrets Manager secret RDS manages for the master user. Grant secretsmanager:GetSecretValue on it in the consumer's identity policy. |
| port | Port of the instance. |
| resource\_id | DbiResourceId, used in rds-db:connect ARNs (arn:aws:rds-db:<region>:<account>:dbuser:<resource id>/<db user>). |
| security\_group\_id | Security group of the instance. Rules are added with allowed\_security\_group\_ids, not by editing the group elsewhere. |
| ssm\_parameter\_names | Names of the SSM parameters that were published (empty when publish\_to\_ssm is false). |
<!-- END_TF_DOCS -->