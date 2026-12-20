variable "team" {
  description = "Owning team; `platform` for a cluster the platform team runs. Part of the cluster name and the first segment of the SSM path."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,28}[a-z0-9]$", var.team))
    error_message = "team must match ^[a-z][a-z0-9-]{1,28}[a-z0-9]$ (lower case, digits, hyphen)."
  }
}

variable "service" {
  description = "Second segment of the cluster name and of the SSM path (for example `eks`)."
  type        = string
  default     = "eks"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,28}[a-z0-9]$", var.service))
    error_message = "service must match ^[a-z][a-z0-9-]{1,28}[a-z0-9]$."
  }
}

variable "environment" {
  description = "Environment of the account the stack is deployed to. `prod` forces deletion protection and at least two nodes per node group."
  type        = string

  validation {
    condition     = contains(["sandbox", "test", "staging", "prod"], var.environment)
    error_message = "environment must be one of sandbox, test, staging, prod."
  }
}

variable "owner" {
  description = "Accountable owner (a team alias or mailbox, no personal data). Becomes the `owner` tag."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9@._-]{1,62}$", var.owner))
    error_message = "owner must be 2-63 characters of a-z, 0-9, @ . _ - and start with a letter or digit."
  }
}

variable "name" {
  description = "Short purpose of the cluster (for example apps). Last part of the cluster name; also the resource segment of the SSM parameter names."
  type        = string
  default     = "main"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,20}[a-z0-9]$", var.name))
    error_message = "name must match ^[a-z][a-z0-9-]{0,20}[a-z0-9]$."
  }
}

variable "data_classification" {
  description = "internal | confidential | pci. `pci` requires a private-endpoint-only API server, customer-managed keys for secrets, logs and node disks, and deletion protection."
  type        = string
  default     = "internal"

  validation {
    condition     = contains(["internal", "confidential", "pci"], var.data_classification)
    error_message = "data_classification must be internal, confidential or pci."
  }
}

variable "kubernetes_version" {
  description = "Kubernetes minor version, for example 1.34. Deliberately has no default: the version is a conscious choice, and an upgrade is a reviewed change. Check the EKS standard-support calendar; extended support is charged."
  type        = string

  validation {
    condition     = can(regex("^1\\.[0-9]{2}$", var.kubernetes_version))
    error_message = "kubernetes_version must look like 1.34."
  }
}

variable "subnet_ids" {
  description = "Private subnets for the control-plane network interfaces and, unless a node group names its own, the nodes. At least two availability zones."
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) >= 2 && alltrue([for s in var.subnet_ids : can(regex("^subnet-[0-9a-f]{8,17}$", s))])
    error_message = "subnet_ids needs at least two subnet ids (subnet-...)."
  }
}

variable "endpoint_public_access" {
  description = "Also expose the Kubernetes API on a public endpoint, restricted to public_access_cidrs. Default false: the API server is reachable only from inside the VPC (private endpoint). Must stay false for data_classification = pci."
  type        = bool
  default     = false
}

variable "public_access_cidrs" {
  description = "CIDR blocks allowed to reach the public endpoint. Required when endpoint_public_access is true; prefixes shorter than /8 (IPv4) or /16 (IPv6) are refused."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for c in var.public_access_cidrs : can(cidrhost(c, 0)) && tonumber(split("/", c)[1]) >= (strcontains(c, ":") ? 16 : 8)])
    error_message = "public_access_cidrs must be valid CIDR blocks with a prefix of at least /8 (IPv4) or /16 (IPv6); any /0 to /7 is refused."
  }
}

variable "access_entries" {
  description = "Who may use the Kubernetes API (EKS access entries; the aws-auth ConfigMap is not used and the cluster creator gets no hidden admin rights). Map of name => { principal_arn (an IAM role), policy (AmazonEKSClusterAdminPolicy | AmazonEKSAdminPolicy | AmazonEKSEditPolicy | AmazonEKSViewPolicy), scope (cluster | namespace), namespaces }."
  type = map(object({
    principal_arn = string
    policy        = string
    scope         = optional(string, "cluster")
    namespaces    = optional(list(string), [])
  }))
  default = {}

  validation {
    condition     = alltrue([for k, v in var.access_entries : can(regex("^[a-z][a-z0-9-]{0,40}$", k))])
    error_message = "access entry names must match ^[a-z][a-z0-9-]{0,40}$."
  }
  validation {
    condition     = alltrue([for k, v in var.access_entries : can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:role/.+$", v.principal_arn))])
    error_message = "principal_arn must be an IAM role ARN (users and the account root cannot be given cluster access)."
  }
  validation {
    condition     = alltrue([for k, v in var.access_entries : contains(["AmazonEKSClusterAdminPolicy", "AmazonEKSAdminPolicy", "AmazonEKSEditPolicy", "AmazonEKSViewPolicy"], v.policy)])
    error_message = "policy must be one of AmazonEKSClusterAdminPolicy, AmazonEKSAdminPolicy, AmazonEKSEditPolicy, AmazonEKSViewPolicy."
  }
  validation {
    condition     = alltrue([for k, v in var.access_entries : (v.scope == "cluster" && length(v.namespaces) == 0) || (v.scope == "namespace" && length(v.namespaces) > 0)])
    error_message = "scope must be `cluster` with no namespaces, or `namespace` with at least one namespace."
  }
  validation {
    condition     = alltrue([for k, v in var.access_entries : v.policy != "AmazonEKSClusterAdminPolicy" || v.scope == "cluster"])
    error_message = "AmazonEKSClusterAdminPolicy is cluster-wide by definition; use AmazonEKSAdminPolicy for a namespace."
  }
}

variable "node_groups" {
  description = "Managed node groups, name => settings. At least one is required (CoreDNS needs nodes). Nodes get IMDSv2 only (hop limit 1, so pods cannot reach the instance role), encrypted EBS volumes, no SSH key and no remote access."
  type = map(object({
    instance_types = optional(list(string), ["m6i.large"])
    ami_type       = optional(string, "AL2023_x86_64_STANDARD")
    capacity_type  = optional(string, "ON_DEMAND")
    min_size       = number
    max_size       = number
    desired_size   = number
    disk_size_gb   = optional(number, 50)
    labels         = optional(map(string), {})
    subnet_ids     = optional(list(string), null)
  }))

  validation {
    condition     = length(var.node_groups) >= 1
    error_message = "at least one node group is required."
  }
  validation {
    condition     = alltrue([for k, v in var.node_groups : can(regex("^[a-z][a-z0-9-]{0,30}$", k))])
    error_message = "node group names must match ^[a-z][a-z0-9-]{0,30}$."
  }
  validation {
    condition     = alltrue([for k, v in var.node_groups : contains(["AL2023_x86_64_STANDARD", "AL2023_ARM_64_STANDARD", "BOTTLEROCKET_x86_64", "BOTTLEROCKET_ARM_64"], v.ami_type)])
    error_message = "ami_type must be AL2023_x86_64_STANDARD, AL2023_ARM_64_STANDARD, BOTTLEROCKET_x86_64 or BOTTLEROCKET_ARM_64 (supported, patched node images only)."
  }
  validation {
    condition     = alltrue([for k, v in var.node_groups : contains(["ON_DEMAND", "SPOT"], v.capacity_type)])
    error_message = "capacity_type must be ON_DEMAND or SPOT."
  }
  validation {
    condition     = alltrue([for k, v in var.node_groups : v.min_size >= 0 && v.min_size <= v.desired_size && v.desired_size <= v.max_size && v.max_size >= 1])
    error_message = "node group sizes must satisfy 0 <= min_size <= desired_size <= max_size and max_size >= 1."
  }
  validation {
    condition     = alltrue([for k, v in var.node_groups : v.disk_size_gb >= 20 && v.disk_size_gb <= 1000])
    error_message = "disk_size_gb must be between 20 and 1000."
  }
  validation {
    condition     = alltrue([for k, v in var.node_groups : length(v.instance_types) >= 1])
    error_message = "each node group needs at least one instance type."
  }
}

variable "addon_versions" {
  description = "Optional pin per add-on (keys: vpc-cni, kube-proxy, coredns, eks-pod-identity-agent), for example { coredns = \"v1.11.4-eksbuild.2\" }. Unset means the EKS default version for the cluster's Kubernetes version, which moves with cluster upgrades."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for k, v in var.addon_versions : contains(["vpc-cni", "kube-proxy", "coredns", "eks-pod-identity-agent"], k)])
    error_message = "addon_versions keys must be vpc-cni, kube-proxy, coredns or eks-pod-identity-agent."
  }
}

variable "secrets_kms_key_arn" {
  description = "Customer-managed key for Kubernetes Secrets (envelope encryption). Null creates a key (rotation on) in this module. Its key policy must let the account's IAM manage it; the module grants the cluster role use of it."
  type        = string
  default     = null

  validation {
    condition     = var.secrets_kms_key_arn == null || can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/[0-9a-f-]+$", coalesce(var.secrets_kms_key_arn, "x")))
    error_message = "secrets_kms_key_arn must be a KMS key ARN, not an alias."
  }
}

variable "logs_kms_key_arn" {
  description = "Customer-managed key for the control-plane log group. Null creates a key in this module whose policy lets CloudWatch Logs use it for this one log group. A supplied key's policy must allow logs.<region>.amazonaws.com."
  type        = string
  default     = null

  validation {
    condition     = var.logs_kms_key_arn == null || can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/[0-9a-f-]+$", coalesce(var.logs_kms_key_arn, "x")))
    error_message = "logs_kms_key_arn must be a KMS key ARN, not an alias."
  }
}

variable "ebs_kms_key_arn" {
  description = "Customer-managed key for node root volumes. Null uses the AWS-managed aws/ebs key (still encrypted). Required for data_classification = pci. The key policy must allow the EKS node/Auto Scaling service-linked roles."
  type        = string
  default     = null

  validation {
    condition     = var.ebs_kms_key_arn == null || can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/[0-9a-f-]+$", coalesce(var.ebs_kms_key_arn, "x")))
    error_message = "ebs_kms_key_arn must be a KMS key ARN, not an alias."
  }
}

variable "log_retention_days" {
  description = "Retention of the control-plane logs (all five log types are always on)."
  type        = number
  default     = 365

  validation {
    condition     = contains([365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.log_retention_days)
    error_message = "log_retention_days must be at least 365 and a value CloudWatch Logs accepts (365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653)."
  }
}

variable "deletion_protection" {
  description = "Block deletion of the cluster. Must stay true in prod and for pci (precondition)."
  type        = bool
  default     = true
}

variable "permissions_boundary_arn" {
  description = "REQUIRED. Permissions-boundary policy ARN (this account) attached to the cluster and node roles the module creates. The pipeline may only create roles with its boundary, so there is no way to skip it."
  type        = string

  validation {
    condition     = var.permissions_boundary_arn != null && can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:policy/([A-Za-z0-9+=,.@_-]+/)*[A-Za-z0-9+=,.@_-]+$", coalesce(var.permissions_boundary_arn, "x")))
    error_message = "permissions_boundary_arn is required and must be an IAM policy ARN (arn:aws:iam::<account>:policy/<name>)."
  }
}

variable "iam_path" {
  description = "IAM path of the two roles the module creates; it must lie under the pipeline's workload role path (modules/iam/github-oidc, default /workload/)."
  type        = string
  default     = "/workload/eks/"

  validation {
    condition     = can(regex("^/[a-z0-9-]+/([a-z0-9-]+/)*$", var.iam_path))
    error_message = "iam_path must look like /workload/eks/."
  }
}

variable "publish_to_ssm" {
  description = "Publish cluster name, ARN, endpoint, cluster security group and node role ARN (identifiers, never secrets or credentials) to SSM Parameter Store under /<team>/<service>/<environment>/<name>/<attribute>."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Extra tags. The module always sets team, service, env, owner and managed-by, and those cannot be overridden."
  type        = map(string)
  default     = {}
}
