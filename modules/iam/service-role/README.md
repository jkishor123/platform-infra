# iam/service-role

A role for a team workload that **cannot exist without the platform's permissions boundary**. Catalog module (ADR 0012, ADR 0014, ADR 0015): teams call it **by git tag**, from a file named `iam.tf` in their stack (CODEOWNERS gives that file to platform and security, so a new role is always reviewed by them):

```hcl
# live/<env>/<account>/payments/jobs/iam.tf
module "worker_role" {
  source = "git::https://github.com/jkishor123/platform-infra.git//modules/iam/service-role?ref=iam-service-role-v1.0.0"

  team                     = "payments"
  service                  = "checkout"
  environment              = "sandbox"
  owner                    = "payments-team"
  name                     = "worker"
  permissions_boundary_arn = "arn:aws:iam::<account id>:policy/tf-apply-boundary"
  trusted_services         = ["pods.eks.amazonaws.com"] # EKS Pod Identity; or ecs-tasks, lambda, ...

  policy_statements = [{
    sid       = "ReadUploads"
    actions   = ["s3:GetObject"]
    resources = ["arn:aws:s3:::payments-checkout-uploads-sandbox-<account id>/*"]
  }]
}
```

## What you get (and cannot change)

- Role name `<team>-<service>-<name>-<environment>` (at most 64 characters) under the path **`<path_root>teams/<team>/`**, default `/workload/teams/<team>/`. The pipeline's boundary lets `tf-apply` manage roles only below `/workload/` (modules/iam/github-oidc), so the team path lives below it.
- **A permissions boundary is required.** There is no default: a null, empty, malformed or other-account `permissions_boundary_arn` fails at plan (a variable validation and, as a second layer, a resource precondition). The team-stack checker additionally requires the literal `arn:aws:iam::<this account>:policy/tf-apply-boundary` and refuses a `path_root` argument.
- Trust is **service principals only** (never accounts, users, federated principals or wildcards; `iam`, `sts` and `organizations` are refused) and pinned to the account with `aws:SourceAccount`. `pods.eks.amazonaws.com` also gets `sts:TagSession`.
- One optional inline policy of **Allow** statements. Refused at plan: a bare `*` action, `iam:`, `sts:`, `organizations:`, `account:`, `sso:` and `identitystore:` actions, KMS key administration, and resources that are not ARNs (no bare `*`). Whatever passes is still capped by the boundary.
- Identifiers (role ARN and name, never credentials) are published to SSM under `/<team>/<service>/<environment>/<name>/<attribute>`.

## Not provided

Cross-account or human trust, managed policies, instance profiles, user and access-key creation, and role changes outside the team path. Ask the platform team for a new module version rather than working around the module.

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
| owner | Accountable owner (a team alias or mailbox, no personal data). Becomes the `owner` tag. | `string` | n/a | yes |
| permissions\_boundary\_arn | REQUIRED. ARN of the permissions-boundary policy in THIS account (the platform's `tf-apply-boundary`, which the pipeline requires on every role it creates). There is no default and no way to create the role without one: the module refuses a null, empty, malformed or foreign-account value. | `string` | n/a | yes |
| service | Service the role belongs to; second segment of the role name and of the SSM path. | `string` | n/a | yes |
| team | Owning team (the folder name under live/<env>/<account>/). Part of the role name, the role path and the SSM path. | `string` | n/a | yes |
| trusted\_services | AWS service principals allowed to assume the role, for example ["ecs-tasks.amazonaws.com"] or ["pods.eks.amazonaws.com"] (EKS Pod Identity). Never accounts, users, wildcards or federated principals: cross-account and human access go through the platform's access layer. The trust statement is also pinned to this account with aws:SourceAccount. | `list(string)` | n/a | yes |
| max\_session\_duration | Maximum session duration in seconds (1 to 12 hours). | `number` | `3600` | no |
| name | Short purpose of the role (for example worker). Last part of the role name; also the resource segment of the SSM parameter names. | `string` | `"role"` | no |
| path\_root | IAM path under which the pipeline may create roles (the `workload_role_path` of modules/iam/github-oidc). The role path is `<path_root>teams/<team>/`, so the pipeline's boundary lets it manage the role and nothing outside that path. | `string` | `"/workload/"` | no |
| policy\_statements | Allow statements of the role's single inline policy: list of { sid, actions, resources, conditions }. Guard rails (all enforced): actions must be `<service>:<Action>` (no bare `*`, no `*:*`), the iam, sts, organizations, account and kms-key-administration services are refused, and resources must be ARNs (no bare `*`). `conditions` is an optional list of { test, variable, values }. The permissions boundary caps whatever is listed here. | ```list(object({ sid = string actions = list(string) resources = list(string) conditions = optional(list(object({ test = string variable = string values = list(string) })), []) }))``` | `[]` | no |
| publish\_to\_ssm | Publish the role ARN and name (identifiers, never secrets) to SSM Parameter Store under /<team>/<service>/<environment>/<name>/<attribute>. | `bool` | `true` | no |
| tags | Extra tags. The module always sets team, service, env, owner and managed-by, and those cannot be overridden. | `map(string)` | `{}` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| role\_arn | ARN of the role. Hand it to the service that assumes it (for example an EKS Pod Identity association). |
| role\_name | Name of the role (the path is not part of the name). |
| role\_path | IAM path of the role: <path\_root>teams/<team>/. |
| ssm\_parameter\_names | Names of the SSM parameters that were published (empty when publish\_to\_ssm is false). |
<!-- END_TF_DOCS -->