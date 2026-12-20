# eks/cluster

An EKS cluster with managed node groups and managed add-ons, hardened by default. **Platform-provided, not a team module** (ADR 0015): it is not in the team catalog of `scripts/check_team_stacks.py`, so a team cannot create a cluster; it deploys onto one. The platform calls it by relative path from a platform stack, or by tag like any versioned module.

```hcl
module "cluster" {
  source = "git::https://github.com/jkishor123/platform-infra.git//modules/eks/cluster?ref=eks-cluster-v1.0.0"

  team                     = "platform"
  environment              = "sandbox"
  owner                    = "platform-team"
  name                     = "apps"
  kubernetes_version       = "1.34" # no default: a conscious choice
  subnet_ids               = ["subnet-...", "subnet-...", "subnet-..."] # private subnets, 2+ AZs
  permissions_boundary_arn = "arn:aws:iam::<account id>:policy/tf-apply-boundary"

  access_entries = {
    admins = { principal_arn = "arn:aws:iam::<account id>:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_PlatformAdmin_...", policy = "AmazonEKSClusterAdminPolicy" }
  }
  node_groups = {
    general = { min_size = 2, max_size = 6, desired_size = 2 }
  }
}
```

## What you get (secure by default)

- **API server private-endpoint-only** by default. A public endpoint needs `endpoint_public_access = true` and explicit `public_access_cidrs` (0.0.0.0/0 is refused); `data_classification = "pci"` forbids it.
- **Envelope encryption of Kubernetes Secrets** with a customer-managed key (created here with rotation on, or `secrets_kms_key_arn`). The cluster role may use that key only (no administration).
- **All five control-plane log types** to a CloudWatch Logs group encrypted with a customer-managed key and kept at least 365 days. The module-created log key's policy lets CloudWatch Logs use it for this one log group only.
- **Access entries only** (`authentication_mode = "API"`, no aws-auth ConfigMap) and **no hidden cluster-admin for whoever runs Terraform** (`bootstrap_cluster_creator_admin_permissions = false`). Who may do what is the `access_entries` map: IAM roles only, four AWS access policies, cluster or namespace scope.
- **Managed add-ons** `vpc-cni`, `kube-proxy`, `eks-pod-identity-agent` and `coredns` (EKS installs no unmanaged copies). Pin versions with `addon_versions`, otherwise the EKS default for the Kubernetes version moves with upgrades. Workloads get AWS permissions through **EKS Pod Identity** (roles from `modules/iam/service-role`), not IRSA and not the node role.
- **Managed node groups from a launch template: IMDSv2 required, hop limit 1** (pods cannot reach the node role), **encrypted gp3 root volume** (CMK with `ebs_kms_key_arn`, required for pci), detailed monitoring, no SSH key, no remote access. AL2023 or Bottlerocket images only.
- Roles (cluster and node) are created **with the required permissions boundary under the pipeline's workload path** (`/workload/eks/`).
- prod and pci: deletion protection required, at least two nodes per node group. pci: customer-managed keys for secrets, logs and disks.
- Identifiers (name, ARN, endpoint, cluster security group, node role; never credentials) are published to SSM under `/<team>/<service>/<environment>/<name>/<attribute>`.

## Limits (read before relying on it)

Verified by mocked `terraform test` and static checks only; the optional Moto harness (`local/run-eks.sh`) covers cluster and node group, not add-ons, access entries or Pod Identity. **Nothing here has run against a real EKS control plane**: add-on and node-group ordering, node join, CNI and CoreDNS health, access-entry behaviour and Pod Identity are unproven (`docs/EXCEPTIONS.md`). The ordering `vpc-cni`, `kube-proxy`, `eks-pod-identity-agent` before nodes and CoreDNS after them is encoded with `depends_on`, which tests cannot see.

## Not provided

Karpenter or an autoscaler, ingress controllers, IRSA/OIDC provider, Fargate profiles, EKS Auto Mode, custom AMIs, extended-support management, VPC and subnet tagging. Ask the platform team for a new module version rather than working around the module.

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |
| aws | ~> 6.0 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| environment | Environment of the account the stack is deployed to. `prod` forces deletion protection and at least two nodes per node group. | `string` | n/a | yes |
| kubernetes\_version | Kubernetes minor version, for example 1.34. Deliberately has no default: the version is a conscious choice, and an upgrade is a reviewed change. Check the EKS standard-support calendar; extended support is charged. | `string` | n/a | yes |
| node\_groups | Managed node groups, name => settings. At least one is required (CoreDNS needs nodes). Nodes get IMDSv2 only (hop limit 1, so pods cannot reach the instance role), encrypted EBS volumes, no SSH key and no remote access. | ```map(object({ instance_types = optional(list(string), ["m6i.large"]) ami_type = optional(string, "AL2023_x86_64_STANDARD") capacity_type = optional(string, "ON_DEMAND") min_size = number max_size = number desired_size = number disk_size_gb = optional(number, 50) labels = optional(map(string), {}) subnet_ids = optional(list(string), null) }))``` | n/a | yes |
| owner | Accountable owner (a team alias or mailbox, no personal data). Becomes the `owner` tag. | `string` | n/a | yes |
| permissions\_boundary\_arn | REQUIRED. Permissions-boundary policy ARN (this account) attached to the cluster and node roles the module creates. The pipeline may only create roles with its boundary, so there is no way to skip it. | `string` | n/a | yes |
| subnet\_ids | Private subnets for the control-plane network interfaces and, unless a node group names its own, the nodes. At least two availability zones. | `list(string)` | n/a | yes |
| team | Owning team; `platform` for a cluster the platform team runs. Part of the cluster name and the first segment of the SSM path. | `string` | n/a | yes |
| access\_entries | Who may use the Kubernetes API (EKS access entries; the aws-auth ConfigMap is not used and the cluster creator gets no hidden admin rights). Map of name => { principal\_arn (an IAM role), policy (AmazonEKSClusterAdminPolicy \| AmazonEKSAdminPolicy \| AmazonEKSEditPolicy \| AmazonEKSViewPolicy), scope (cluster \| namespace), namespaces }. | ```map(object({ principal_arn = string policy = string scope = optional(string, "cluster") namespaces = optional(list(string), []) }))``` | `{}` | no |
| addon\_versions | Optional pin per add-on (keys: vpc-cni, kube-proxy, coredns, eks-pod-identity-agent), for example { coredns = "v1.11.4-eksbuild.2" }. Unset means the EKS default version for the cluster's Kubernetes version, which moves with cluster upgrades. | `map(string)` | `{}` | no |
| data\_classification | internal \| confidential \| pci. `pci` requires a private-endpoint-only API server, customer-managed keys for secrets, logs and node disks, and deletion protection. | `string` | `"internal"` | no |
| deletion\_protection | Block deletion of the cluster. Must stay true in prod and for pci (precondition). | `bool` | `true` | no |
| ebs\_kms\_key\_arn | Customer-managed key for node root volumes. Null uses the AWS-managed aws/ebs key (still encrypted). Required for data\_classification = pci. The key policy must allow the EKS node/Auto Scaling service-linked roles. | `string` | `null` | no |
| endpoint\_public\_access | Also expose the Kubernetes API on a public endpoint, restricted to public\_access\_cidrs. Default false: the API server is reachable only from inside the VPC (private endpoint). Must stay false for data\_classification = pci. | `bool` | `false` | no |
| iam\_path | IAM path of the two roles the module creates; it must lie under the pipeline's workload role path (modules/iam/github-oidc, default /workload/). | `string` | `"/workload/eks/"` | no |
| log\_retention\_days | Retention of the control-plane logs (all five log types are always on). | `number` | `365` | no |
| logs\_kms\_key\_arn | Customer-managed key for the control-plane log group. Null creates a key in this module whose policy lets CloudWatch Logs use it for this one log group. A supplied key's policy must allow logs.<region>.amazonaws.com. | `string` | `null` | no |
| name | Short purpose of the cluster (for example apps). Last part of the cluster name; also the resource segment of the SSM parameter names. | `string` | `"main"` | no |
| public\_access\_cidrs | CIDR blocks allowed to reach the public endpoint. Required when endpoint\_public\_access is true; prefixes shorter than /8 (IPv4) or /16 (IPv6) are refused. | `list(string)` | `[]` | no |
| publish\_to\_ssm | Publish cluster name, ARN, endpoint, cluster security group and node role ARN (identifiers, never secrets or credentials) to SSM Parameter Store under /<team>/<service>/<environment>/<name>/<attribute>. | `bool` | `true` | no |
| secrets\_kms\_key\_arn | Customer-managed key for Kubernetes Secrets (envelope encryption). Null creates a key (rotation on) in this module. Its key policy must let the account's IAM manage it; the module grants the cluster role use of it. | `string` | `null` | no |
| service | Second segment of the cluster name and of the SSM path (for example `eks`). | `string` | `"eks"` | no |
| tags | Extra tags. The module always sets team, service, env, owner and managed-by, and those cannot be overridden. | `map(string)` | `{}` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| cluster\_arn | ARN of the cluster. |
| cluster\_endpoint | Kubernetes API endpoint. Private (reachable from the VPC and attached networks) unless endpoint\_public\_access is true. |
| cluster\_name | Name of the cluster: <team>-<service>-<name>-<environment>. |
| cluster\_role\_arn | ARN of the cluster (control-plane) IAM role. |
| cluster\_security\_group\_id | EKS-managed cluster security group (shared by the control plane and managed nodes). Reference it, for example, to allow nodes to reach a database security group. |
| log\_group\_name | CloudWatch Logs group with the api, audit, authenticator, controllerManager and scheduler logs. |
| logs\_kms\_key\_arn | Key that encrypts the control-plane log group (created here or supplied). |
| node\_group\_names | Names of the managed node groups. |
| node\_role\_arn | ARN of the node IAM role. Workloads do not use it: they get their own roles through EKS Pod Identity (see modules/iam/service-role). |
| secrets\_kms\_key\_arn | Key that envelope-encrypts Kubernetes Secrets (created here or supplied). |
| ssm\_parameter\_names | Names of the SSM parameters that were published (empty when publish\_to\_ssm is false). |
<!-- END_TF_DOCS -->