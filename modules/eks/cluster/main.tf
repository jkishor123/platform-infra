data "aws_caller_identity" "this" {}
data "aws_region" "this" {}
data "aws_partition" "this" {}

locals {
  account_id   = data.aws_caller_identity.this.account_id
  region       = data.aws_region.this.region
  partition    = data.aws_partition.this.partition
  cluster_name = "${var.team}-${var.service}-${var.name}-${var.environment}"
  log_group    = "/aws/eks/${local.cluster_name}/cluster"
  is_pci       = var.data_classification == "pci"
  is_prod      = var.environment == "prod"
  ssm_prefix   = "/${var.team}/${var.service}/${var.environment}/${var.name}"
  tags = merge(var.tags, {
    team         = var.team
    service      = var.service
    env          = var.environment
    owner        = var.owner
    "managed-by" = "terraform"
  })

  create_secrets_key = var.secrets_kms_key_arn == null
  create_logs_key    = var.logs_kms_key_arn == null
  secrets_key_arn    = local.create_secrets_key ? aws_kms_key.secrets[0].arn : var.secrets_kms_key_arn
  logs_key_arn       = local.create_logs_key ? aws_kms_key.logs[0].arn : var.logs_kms_key_arn

  access_policy_prefix = "arn:${local.partition}:eks::aws:cluster-access-policy"
  node_policies = [
    "arn:${local.partition}:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:${local.partition}:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:${local.partition}:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
  ]
  # Every node group may name its own subnets (for example a pod-only subnet); the default is the cluster's.
  node_subnets = { for k, g in var.node_groups : k => coalesce(g.subnet_ids, var.subnet_ids) }
}

# ---------------------------------------------------------------- encryption keys
data "aws_iam_policy_document" "secrets_key" {
  #checkov:skip=CKV_AWS_109:In a key policy Resource "*" means "this key"; account-root kms:* is the standard way to keep a key administrable by IAM
  #checkov:skip=CKV_AWS_111:Same: the policy is attached to exactly one key
  #checkov:skip=CKV_AWS_356:Same: Resource "*" in a key policy is the key itself
  statement {
    sid       = "AccountAdministration"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:${local.partition}:iam::${local.account_id}:root"]
    }
  }
}

resource "aws_kms_key" "secrets" {
  count                   = local.create_secrets_key ? 1 : 0
  description             = "EKS ${local.cluster_name}: envelope encryption of Kubernetes Secrets"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.secrets_key.json
  tags                    = local.tags
}

resource "aws_kms_alias" "secrets" {
  count         = local.create_secrets_key ? 1 : 0
  name          = "alias/${local.cluster_name}-secrets"
  target_key_id = aws_kms_key.secrets[0].key_id
}

data "aws_iam_policy_document" "logs_key" {
  #checkov:skip=CKV_AWS_109:In a key policy Resource "*" means "this key"; account-root kms:* is the standard way to keep a key administrable by IAM
  #checkov:skip=CKV_AWS_111:Same: the policy is attached to exactly one key
  #checkov:skip=CKV_AWS_356:Same: Resource "*" in a key policy is the key itself
  statement {
    sid       = "AccountAdministration"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:${local.partition}:iam::${local.account_id}:root"]
    }
  }
  statement {
    sid       = "CloudWatchLogsForThisLogGroupOnly"
    effect    = "Allow"
    actions   = ["kms:Encrypt*", "kms:Decrypt*", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Describe*"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["logs.${local.region}.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:${local.log_group}"]
    }
  }
}

resource "aws_kms_key" "logs" {
  count                   = local.create_logs_key ? 1 : 0
  description             = "EKS ${local.cluster_name}: control-plane log group"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.logs_key.json
  tags                    = local.tags
}

resource "aws_kms_alias" "logs" {
  count         = local.create_logs_key ? 1 : 0
  name          = "alias/${local.cluster_name}-logs"
  target_key_id = aws_kms_key.logs[0].key_id
}

resource "aws_cloudwatch_log_group" "cluster" {
  name              = local.log_group
  retention_in_days = var.log_retention_days
  kms_key_id        = local.logs_key_arn
  tags              = local.tags
}

# ---------------------------------------------------------------- IAM roles (boundary required, path under the pipeline's workload path)
data "aws_iam_policy_document" "cluster_trust" {
  statement {
    sid     = "EksControlPlane"
    effect  = "Allow"
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "cluster" {
  name                 = "${local.cluster_name}-cluster"
  path                 = var.iam_path
  assume_role_policy   = data.aws_iam_policy_document.cluster_trust.json
  permissions_boundary = var.permissions_boundary_arn
  tags                 = local.tags

  lifecycle {
    precondition {
      condition     = can(regex("^arn:aws[a-z-]*:iam::${local.account_id}:policy/", var.permissions_boundary_arn))
      error_message = "permissions_boundary_arn must be a policy in this account."
    }
    precondition {
      condition     = length(local.cluster_name) <= 50
      error_message = "The cluster name <team>-<service>-<name>-<environment> must be at most 50 characters (it prefixes the role names); shorten team, service or name."
    }
  }
}

resource "aws_iam_role_policy_attachment" "cluster" {
  role       = aws_iam_role.cluster.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonEKSClusterPolicy"
}

data "aws_iam_policy_document" "cluster_kms" {
  statement {
    sid       = "UseSecretsKey"
    effect    = "Allow"
    actions   = ["kms:Encrypt", "kms:Decrypt", "kms:ListGrants", "kms:DescribeKey", "kms:CreateGrant"]
    resources = [local.secrets_key_arn]
  }
}

resource "aws_iam_role_policy" "cluster_kms" {
  name   = "secrets-encryption-key"
  role   = aws_iam_role.cluster.id
  policy = data.aws_iam_policy_document.cluster_kms.json
}

data "aws_iam_policy_document" "node_trust" {
  statement {
    sid     = "Ec2Nodes"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "node" {
  name                 = "${local.cluster_name}-node"
  path                 = var.iam_path
  assume_role_policy   = data.aws_iam_policy_document.node_trust.json
  permissions_boundary = var.permissions_boundary_arn
  tags                 = local.tags
}

resource "aws_iam_role_policy_attachment" "node" {
  for_each   = toset(local.node_policies)
  role       = aws_iam_role.node.name
  policy_arn = each.value
}

# ---------------------------------------------------------------- cluster
resource "aws_eks_cluster" "this" {
  name                          = local.cluster_name
  version                       = var.kubernetes_version
  role_arn                      = aws_iam_role.cluster.arn
  enabled_cluster_log_types     = ["api", "audit", "authenticator", "controllerManager", "scheduler"]
  deletion_protection           = var.deletion_protection
  bootstrap_self_managed_addons = false # add-ons are managed resources below, so nothing runs unmanaged on the nodes
  tags                          = local.tags

  vpc_config {
    subnet_ids              = var.subnet_ids
    endpoint_private_access = true
    endpoint_public_access  = var.endpoint_public_access
    public_access_cidrs     = var.endpoint_public_access ? var.public_access_cidrs : null
  }

  access_config {
    authentication_mode                         = "API" # access entries only; no aws-auth ConfigMap
    bootstrap_cluster_creator_admin_permissions = false # the identity that runs Terraform gets no hidden cluster-admin
  }

  encryption_config {
    resources = ["secrets"]
    provider {
      key_arn = local.secrets_key_arn
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.cluster,
    aws_iam_role_policy_attachment.cluster,
    aws_iam_role_policy.cluster_kms,
  ]

  lifecycle {
    precondition {
      condition     = !local.is_pci || !var.endpoint_public_access
      error_message = "data_classification = \"pci\" requires a private-endpoint-only API server (endpoint_public_access = false)."
    }
    precondition {
      condition     = !var.endpoint_public_access || length(var.public_access_cidrs) > 0
      error_message = "endpoint_public_access = true requires public_access_cidrs (a public endpoint open to the world is never created)."
    }
    precondition {
      condition     = !(local.is_pci || local.is_prod) || var.deletion_protection
      error_message = "deletion_protection must stay true in prod and for pci clusters."
    }
    precondition {
      condition     = !local.is_pci || (var.ebs_kms_key_arn != null && var.secrets_kms_key_arn != null && var.logs_kms_key_arn != null)
      error_message = "data_classification = \"pci\" requires secrets_kms_key_arn, logs_kms_key_arn and ebs_kms_key_arn (customer-managed keys that the cardholder-data owners control)."
    }
  }
}

# ---------------------------------------------------------------- who may use the API
resource "aws_eks_access_entry" "this" {
  for_each      = var.access_entries
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = each.value.principal_arn
  type          = "STANDARD"
  tags          = local.tags
}

resource "aws_eks_access_policy_association" "this" {
  for_each      = var.access_entries
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = each.value.principal_arn
  policy_arn    = "${local.access_policy_prefix}/${each.value.policy}"

  access_scope {
    type       = each.value.scope
    namespaces = each.value.scope == "namespace" ? each.value.namespaces : null
  }

  depends_on = [aws_eks_access_entry.this]
}

# ---------------------------------------------------------------- nodes
resource "aws_launch_template" "node" {
  for_each    = var.node_groups
  name_prefix = "${local.cluster_name}-${each.key}-"
  description = "EKS nodes ${local.cluster_name}/${each.key}: IMDSv2 only, encrypted root volume"

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "disabled"
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = each.value.disk_size_gb
      volume_type           = "gp3"
      encrypted             = true
      kms_key_id            = var.ebs_kms_key_arn
      delete_on_termination = true
    }
  }

  monitoring {
    enabled = true
  }

  tag_specifications {
    resource_type = "instance"
    tags          = merge(local.tags, { Name = "${local.cluster_name}-${each.key}" })
  }
  tag_specifications {
    resource_type = "volume"
    tags          = local.tags
  }

  tags = local.tags

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_eks_node_group" "this" {
  for_each        = var.node_groups
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = each.key
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = local.node_subnets[each.key]
  instance_types  = each.value.instance_types
  ami_type        = each.value.ami_type
  capacity_type   = each.value.capacity_type
  labels          = each.value.labels
  tags            = local.tags

  launch_template {
    id      = aws_launch_template.node[each.key].id
    version = aws_launch_template.node[each.key].latest_version
  }

  scaling_config {
    min_size     = each.value.min_size
    max_size     = each.value.max_size
    desired_size = each.value.desired_size
  }

  update_config {
    max_unavailable_percentage = 33
  }

  # Nodes only become Ready once the CNI and kube-proxy exist.
  depends_on = [
    aws_iam_role_policy_attachment.node,
    aws_eks_addon.before_compute,
  ]

  lifecycle {
    ignore_changes = [scaling_config[0].desired_size] # a cluster autoscaler or Karpenter owns the running size

    precondition {
      condition     = !(local.is_prod || local.is_pci) || each.value.min_size >= 2
      error_message = "in prod and for pci every node group needs min_size >= 2 (one node loss must not take the group down)."
    }
  }
}

# ---------------------------------------------------------------- managed add-ons
# vpc-cni, kube-proxy and the Pod Identity agent are DaemonSets: they can be created before any node exists, and nodes need them.
resource "aws_eks_addon" "before_compute" {
  for_each                    = toset(["vpc-cni", "kube-proxy", "eks-pod-identity-agent"])
  cluster_name                = aws_eks_cluster.this.name
  addon_name                  = each.value
  addon_version               = lookup(var.addon_versions, each.value, null)
  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"
  tags                        = local.tags
}

# CoreDNS is a Deployment: it needs nodes to schedule on.
resource "aws_eks_addon" "coredns" {
  cluster_name                = aws_eks_cluster.this.name
  addon_name                  = "coredns"
  addon_version               = lookup(var.addon_versions, "coredns", null)
  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"
  tags                        = local.tags

  depends_on = [aws_eks_node_group.this]
}

# ---------------------------------------------------------------- published connection details
resource "aws_ssm_parameter" "this" {
  #checkov:skip=CKV2_AWS_34:Values are names, ARNs and an endpoint, not secrets; consumers read them without KMS permissions. Credentials never go here.
  for_each = var.publish_to_ssm ? {
    cluster_name              = aws_eks_cluster.this.name
    cluster_arn               = aws_eks_cluster.this.arn
    cluster_endpoint          = aws_eks_cluster.this.endpoint
    cluster_security_group_id = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
    node_role_arn             = aws_iam_role.node.arn
  } : {}
  name  = "${local.ssm_prefix}/${each.key}"
  type  = "String"
  value = each.value
  tags  = local.tags
}
