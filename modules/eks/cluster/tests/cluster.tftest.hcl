# Real provider in plan mode with dummy credentials: nothing here calls AWS. Identity, region and partition are fixed.
provider "aws" {
  region                      = "eu-central-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

override_data {
  target = data.aws_caller_identity.this
  values = { account_id = "111111111111" }
}

override_data {
  target = data.aws_region.this
  values = { region = "eu-central-1" }
}

override_data {
  target = data.aws_partition.this
  values = { partition = "aws" }
}

variables {
  team                     = "platform"
  environment              = "sandbox"
  owner                    = "platform-team"
  name                     = "apps"
  kubernetes_version       = "1.34"
  subnet_ids               = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1", "subnet-0123456789abcdef2"]
  permissions_boundary_arn = "arn:aws:iam::111111111111:policy/tf-apply-boundary"
  node_groups = {
    general = { min_size = 1, max_size = 3, desired_size = 2 }
  }
}

run "name_and_version" {
  command = plan
  assert {
    condition     = aws_eks_cluster.this.name == "platform-eks-apps-sandbox" && aws_eks_cluster.this.version == "1.34"
    error_message = "cluster name must be <team>-<service>-<name>-<env>, version as requested"
  }
}

# ---------------------------------------------------------------- API endpoint
run "private_endpoint_only_by_default" {
  command = plan
  assert {
    condition     = aws_eks_cluster.this.vpc_config[0].endpoint_private_access == true && aws_eks_cluster.this.vpc_config[0].endpoint_public_access == false
    error_message = "the API server must be private-only by default"
  }
}

run "public_endpoint_needs_cidrs" {
  command = plan
  variables {
    endpoint_public_access = true
  }
  expect_failures = [aws_eks_cluster.this]
}

run "public_endpoint_with_cidrs_is_restricted" {
  command = plan
  variables {
    endpoint_public_access = true
    public_access_cidrs    = ["203.0.113.0/24"]
  }
  assert {
    condition     = aws_eks_cluster.this.vpc_config[0].endpoint_public_access == true && contains(aws_eks_cluster.this.vpc_config[0].public_access_cidrs, "203.0.113.0/24")
    error_message = "the public endpoint is limited to the given CIDRs"
  }
}

run "open_to_the_world_is_refused" {
  command = plan
  variables {
    endpoint_public_access = true
    public_access_cidrs    = ["0.0.0.0/0"]
  }
  expect_failures = [var.public_access_cidrs]
}

run "almost_open_to_the_world_is_refused" {
  command = plan
  variables {
    endpoint_public_access = true
    public_access_cidrs    = ["0.0.0.0/1", "10.0.0.0/0"]
  }
  expect_failures = [var.public_access_cidrs]
}

run "pci_refuses_a_public_endpoint" {
  command = plan
  variables {
    data_classification    = "pci"
    environment            = "staging"
    endpoint_public_access = true
    public_access_cidrs    = ["203.0.113.0/24"]
    secrets_kms_key_arn    = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ab"
    logs_kms_key_arn       = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ac"
    ebs_kms_key_arn        = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ad"
  }
  expect_failures = [aws_eks_cluster.this]
}

run "pci_needs_all_customer_managed_keys" {
  command = plan
  variables {
    data_classification = "pci"
    environment         = "staging"
  }
  expect_failures = [aws_eks_cluster.this]
}

run "pci_compliant_cluster_plans" {
  command = plan
  variables {
    data_classification = "pci"
    environment         = "staging"
    secrets_kms_key_arn = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ab"
    logs_kms_key_arn    = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ac"
    ebs_kms_key_arn     = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ad"
    node_groups         = { general = { min_size = 2, max_size = 3, desired_size = 2 } }
  }
  assert {
    condition     = aws_eks_cluster.this.vpc_config[0].endpoint_public_access == false && length(aws_kms_key.secrets) == 0 && length(aws_kms_key.logs) == 0
    error_message = "a pci cluster is private and uses the supplied keys instead of creating its own"
  }
}

# ---------------------------------------------------------------- encryption and logging
run "secrets_are_envelope_encrypted_with_a_key_the_module_creates" {
  command = plan
  assert {
    condition     = length(aws_kms_key.secrets) == 1 && aws_kms_key.secrets[0].enable_key_rotation == true
    error_message = "a rotating customer-managed key must be created when none is supplied"
  }
  assert {
    condition     = toset(aws_eks_cluster.this.encryption_config[0].resources) == toset(["secrets"])
    error_message = "Kubernetes Secrets must be encrypted"
  }
}

run "supplied_secrets_key_is_used" {
  command = plan
  variables {
    secrets_kms_key_arn = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ab"
  }
  assert {
    condition     = length(aws_kms_key.secrets) == 0 && one(aws_eks_cluster.this.encryption_config[0].provider).key_arn == var.secrets_kms_key_arn
    error_message = "the supplied key must reach the cluster and no second key may be created"
  }
}

run "key_alias_is_refused" {
  command = plan
  variables {
    secrets_kms_key_arn = "arn:aws:kms:eu-central-1:111111111111:alias/mine"
  }
  expect_failures = [var.secrets_kms_key_arn]
}

run "all_five_log_types_go_to_an_encrypted_group" {
  command = plan
  assert {
    condition     = toset(aws_eks_cluster.this.enabled_cluster_log_types) == toset(["api", "audit", "authenticator", "controllerManager", "scheduler"])
    error_message = "all five control-plane log types must be enabled"
  }
  assert {
    condition     = aws_cloudwatch_log_group.cluster.name == "/aws/eks/platform-eks-apps-sandbox/cluster" && aws_cloudwatch_log_group.cluster.retention_in_days == 365
    error_message = "the log group is the one EKS writes to, kept 365 days"
  }
  assert {
    condition     = length(aws_kms_key.logs) == 1 && aws_kms_key.logs[0].enable_key_rotation == true
    error_message = "the log group needs a rotating customer-managed key"
  }
}

run "logs_key_policy_is_limited_to_this_log_group" {
  command = plan
  assert {
    condition     = [for st in data.aws_iam_policy_document.logs_key.statement : st.sid] == ["AccountAdministration", "CloudWatchLogsForThisLogGroupOnly"]
    error_message = "the key policy has the account-administration and the log-group statements"
  }
  assert {
    condition     = contains(flatten([for c in one([for st in data.aws_iam_policy_document.logs_key.statement : st if st.sid == "CloudWatchLogsForThisLogGroupOnly"]).condition : tolist(c.values)]), "arn:aws:logs:eu-central-1:111111111111:log-group:/aws/eks/platform-eks-apps-sandbox/cluster")
    error_message = "CloudWatch Logs may use the key only for this cluster's log group (encryption context)"
  }
  assert {
    condition     = contains(flatten([for p in one([for st in data.aws_iam_policy_document.logs_key.statement : st if st.sid == "CloudWatchLogsForThisLogGroupOnly"]).principals : tolist(p.identifiers)]), "logs.eu-central-1.amazonaws.com")
    error_message = "only the regional CloudWatch Logs service principal may use the key"
  }
}

run "log_retention_below_a_year_is_refused" {
  command = plan
  variables {
    log_retention_days = 30
  }
  expect_failures = [var.log_retention_days]
}

# ---------------------------------------------------------------- authentication
run "access_entries_only_and_no_hidden_admin" {
  command = plan
  assert {
    condition     = aws_eks_cluster.this.access_config[0].authentication_mode == "API" && aws_eks_cluster.this.access_config[0].bootstrap_cluster_creator_admin_permissions == false
    error_message = "access entries only; the creator must not get implicit cluster-admin"
  }
}

run "access_entries_become_entries_and_policy_associations" {
  command = plan
  variables {
    access_entries = {
      admins = { principal_arn = "arn:aws:iam::111111111111:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_PlatformAdmin_abc", policy = "AmazonEKSClusterAdminPolicy" }
      shop   = { principal_arn = "arn:aws:iam::111111111111:role/shop-deployer", policy = "AmazonEKSEditPolicy", scope = "namespace", namespaces = ["shop"] }
    }
  }
  assert {
    condition     = length(aws_eks_access_entry.this) == 2 && length(aws_eks_access_policy_association.this) == 2
    error_message = "one entry and one policy association per access entry"
  }
  assert {
    condition     = aws_eks_access_policy_association.this["admins"].policy_arn == "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy" && aws_eks_access_policy_association.this["admins"].access_scope[0].type == "cluster"
    error_message = "the admin entry is cluster-scoped with the cluster-admin access policy"
  }
  assert {
    condition     = aws_eks_access_policy_association.this["shop"].access_scope[0].type == "namespace" && aws_eks_access_policy_association.this["shop"].access_scope[0].namespaces == toset(["shop"])
    error_message = "the team entry is limited to its namespace"
  }
}

run "access_entry_for_a_user_is_refused" {
  command = plan
  variables {
    access_entries = {
      bad = { principal_arn = "arn:aws:iam::111111111111:user/someone", policy = "AmazonEKSViewPolicy" }
    }
  }
  expect_failures = [var.access_entries]
}

run "access_entry_for_the_root_is_refused" {
  command = plan
  variables {
    access_entries = {
      bad = { principal_arn = "arn:aws:iam::111111111111:root", policy = "AmazonEKSViewPolicy" }
    }
  }
  expect_failures = [var.access_entries]
}

run "unknown_access_policy_is_refused" {
  command = plan
  variables {
    access_entries = {
      bad = { principal_arn = "arn:aws:iam::111111111111:role/x", policy = "AmazonEKSAdminViewPolicy" }
    }
  }
  expect_failures = [var.access_entries]
}

run "namespace_scope_needs_namespaces" {
  command = plan
  variables {
    access_entries = {
      bad = { principal_arn = "arn:aws:iam::111111111111:role/x", policy = "AmazonEKSEditPolicy", scope = "namespace" }
    }
  }
  expect_failures = [var.access_entries]
}

run "cluster_admin_cannot_be_namespaced" {
  command = plan
  variables {
    access_entries = {
      bad = { principal_arn = "arn:aws:iam::111111111111:role/x", policy = "AmazonEKSClusterAdminPolicy", scope = "namespace", namespaces = ["a"] }
    }
  }
  expect_failures = [var.access_entries]
}

# ---------------------------------------------------------------- nodes
run "nodes_require_imdsv2_and_encrypted_disks" {
  command = plan
  assert {
    condition     = aws_launch_template.node["general"].metadata_options[0].http_tokens == "required" && aws_launch_template.node["general"].metadata_options[0].http_endpoint == "enabled"
    error_message = "IMDSv2 must be required"
  }
  assert {
    condition     = aws_launch_template.node["general"].metadata_options[0].http_put_response_hop_limit == 1
    error_message = "hop limit 1 keeps pods away from the node role's credentials"
  }
  assert {
    condition     = aws_launch_template.node["general"].block_device_mappings[0].ebs[0].encrypted == "true" && aws_launch_template.node["general"].block_device_mappings[0].ebs[0].volume_size == 50
    error_message = "the root volume must be encrypted"
  }
}

run "ebs_key_reaches_the_volumes" {
  command = plan
  variables {
    ebs_kms_key_arn = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ad"
  }
  assert {
    condition     = aws_launch_template.node["general"].block_device_mappings[0].ebs[0].kms_key_id == var.ebs_kms_key_arn
    error_message = "the customer-managed key must encrypt the node volumes"
  }
}

run "node_group_uses_the_launch_template_and_no_ssh" {
  command = plan
  assert {
    condition     = length(aws_eks_node_group.this["general"].remote_access) == 0
    error_message = "no SSH key and no remote access on nodes"
  }
  assert {
    condition     = aws_eks_node_group.this["general"].scaling_config[0].min_size == 1 && aws_eks_node_group.this["general"].scaling_config[0].max_size == 3 && aws_eks_node_group.this["general"].ami_type == "AL2023_x86_64_STANDARD" && aws_eks_node_group.this["general"].capacity_type == "ON_DEMAND"
    error_message = "sizes and image defaults must reach the node group"
  }
  assert {
    condition     = length(aws_eks_node_group.this["general"].launch_template) == 1
    error_message = "the node group must use the hardened launch template"
  }
}

run "node_group_subnets_default_to_the_cluster_subnets" {
  command = plan
  variables {
    node_groups = {
      general = { min_size = 1, max_size = 3, desired_size = 2 }
      pods    = { min_size = 1, max_size = 3, desired_size = 2, subnet_ids = ["subnet-0123456789abcdef9", "subnet-0123456789abcdee8"] }
    }
  }
  assert {
    condition     = length(aws_eks_node_group.this["general"].subnet_ids) == 3 && length(aws_eks_node_group.this["pods"].subnet_ids) == 2
    error_message = "a node group uses its own subnets when given, the cluster's otherwise"
  }
}

run "node_group_size_order_is_checked" {
  command = plan
  variables {
    node_groups = { general = { min_size = 3, max_size = 2, desired_size = 2 } }
  }
  expect_failures = [var.node_groups]
}

run "disk_size_bounds" {
  command = plan
  variables {
    node_groups = { general = { min_size = 1, max_size = 2, desired_size = 1, disk_size_gb = 10 } }
  }
  expect_failures = [var.node_groups]
}

run "unsupported_image_type_is_refused" {
  command = plan
  variables {
    node_groups = { general = { min_size = 1, max_size = 2, desired_size = 1, ami_type = "CUSTOM" } }
  }
  expect_failures = [var.node_groups]
}

run "a_cluster_without_nodes_is_refused" {
  command = plan
  variables {
    node_groups = {}
  }
  expect_failures = [var.node_groups]
}

run "pci_needs_two_nodes_per_group_too" {
  command = plan
  variables {
    data_classification = "pci"
    environment         = "staging"
    secrets_kms_key_arn = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ab"
    logs_kms_key_arn    = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ac"
    ebs_kms_key_arn     = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ad"
  }
  expect_failures = [aws_eks_node_group.this["general"]]
}

run "prod_needs_two_nodes_per_group" {
  command = plan
  variables {
    environment = "prod"
  }
  expect_failures = [aws_eks_node_group.this["general"]]
}

run "prod_with_two_nodes_is_accepted" {
  command = plan
  variables {
    environment = "prod"
    node_groups = { general = { min_size = 2, max_size = 4, desired_size = 2 } }
  }
  assert {
    condition     = aws_eks_cluster.this.deletion_protection == true
    error_message = "prod keeps deletion protection"
  }
}

run "prod_refuses_no_deletion_protection" {
  command = plan
  variables {
    environment         = "prod"
    deletion_protection = false
    node_groups         = { general = { min_size = 2, max_size = 4, desired_size = 2 } }
  }
  expect_failures = [aws_eks_cluster.this]
}

# ---------------------------------------------------------------- add-ons
run "managed_addons_replace_self_managed_ones" {
  command = plan
  assert {
    condition     = aws_eks_cluster.this.bootstrap_self_managed_addons == false
    error_message = "EKS must not install unmanaged copies of the add-ons"
  }
  assert {
    condition     = toset(keys(aws_eks_addon.before_compute)) == toset(["vpc-cni", "kube-proxy", "eks-pod-identity-agent"]) && aws_eks_addon.coredns.addon_name == "coredns"
    error_message = "vpc-cni, kube-proxy, eks-pod-identity-agent and coredns must be managed add-ons"
  }
}

run "addon_pins_reach_the_addons" {
  command = plan
  variables {
    addon_versions = { coredns = "v1.12.1-eksbuild.2" }
  }
  assert {
    condition     = aws_eks_addon.coredns.addon_version == "v1.12.1-eksbuild.2"
    error_message = "the pin must reach the add-on"
  }
}

run "unknown_addon_key_is_refused" {
  command = plan
  variables {
    addon_versions = { metrics-server = "v1" }
  }
  expect_failures = [var.addon_versions]
}

# ---------------------------------------------------------------- IAM
run "roles_carry_the_boundary_and_the_workload_path" {
  command = plan
  assert {
    condition     = aws_iam_role.cluster.permissions_boundary == var.permissions_boundary_arn && aws_iam_role.node.permissions_boundary == var.permissions_boundary_arn
    error_message = "both roles must carry the permissions boundary"
  }
  assert {
    condition     = aws_iam_role.cluster.path == "/workload/eks/" && aws_iam_role.node.path == "/workload/eks/"
    error_message = "roles must live under the pipeline's workload path"
  }
}

run "node_role_has_the_three_managed_policies_and_nothing_else" {
  command = plan
  assert {
    condition     = toset(keys(aws_iam_role_policy_attachment.node)) == toset(["arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy", "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy", "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"])
    error_message = "worker, CNI and read-only registry policies only"
  }
}

run "boundary_is_required" {
  command = plan
  variables {
    permissions_boundary_arn = null
  }
  expect_failures = [var.permissions_boundary_arn]
}

run "boundary_from_another_account_is_refused" {
  command = plan
  variables {
    permissions_boundary_arn = "arn:aws:iam::222222222222:policy/tf-apply-boundary"
  }
  expect_failures = [aws_iam_role.cluster]
}

run "cluster_name_length_is_checked" {
  command = plan
  variables {
    team = "aaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    name = "appsappsapps"
  }
  expect_failures = [aws_iam_role.cluster]
}

run "kubernetes_version_shape" {
  command = plan
  variables {
    kubernetes_version = "latest"
  }
  expect_failures = [var.kubernetes_version]
}

# ---------------------------------------------------------------- publication and tags
run "ssm_parameters_follow_the_convention" {
  command = plan
  assert {
    condition     = toset(keys(aws_ssm_parameter.this)) == toset(["cluster_name", "cluster_arn", "cluster_endpoint", "cluster_security_group_id", "node_role_arn"])
    error_message = "the connection details published are name, ARN, endpoint, security group and node role"
  }
}

run "ssm_publication_can_be_switched_off" {
  command = plan
  variables {
    publish_to_ssm = false
  }
  assert {
    condition     = length(aws_ssm_parameter.this) == 0
    error_message = "no parameters when publish_to_ssm = false"
  }
}

run "tags_cannot_be_overridden" {
  command = plan
  variables {
    tags = { team = "someone-else", cost-centre = "42" }
  }
  assert {
    condition     = aws_eks_cluster.this.tags["team"] == "platform" && aws_eks_cluster.this.tags["cost-centre"] == "42" && aws_eks_cluster.this.tags["managed-by"] == "terraform"
    error_message = "module tags win over caller tags; extra tags are kept"
  }
}
