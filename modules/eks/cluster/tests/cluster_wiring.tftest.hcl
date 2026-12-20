# Mocked provider, apply mode: computed values (ARNs, ids, endpoint) exist, so the wiring between the resources can be compared.
# A mock run replaces data-source JSON, so policy documents are checked through their statement arguments.
mock_provider "aws" {}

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

override_data {
  target = data.aws_iam_policy_document.secrets_key
  values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"sts:AssumeRole\",\"Principal\":{\"Service\":\"eks.amazonaws.com\"}}]}" }
}

override_data {
  target = data.aws_iam_policy_document.logs_key
  values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"sts:AssumeRole\",\"Principal\":{\"Service\":\"eks.amazonaws.com\"}}]}" }
}

override_data {
  target = data.aws_iam_policy_document.cluster_trust
  values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"sts:AssumeRole\",\"Principal\":{\"Service\":\"eks.amazonaws.com\"}}]}" }
}

override_data {
  target = data.aws_iam_policy_document.node_trust
  values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"sts:AssumeRole\",\"Principal\":{\"Service\":\"eks.amazonaws.com\"}}]}" }
}

override_data {
  target = data.aws_iam_policy_document.cluster_kms
  values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"sts:AssumeRole\",\"Principal\":{\"Service\":\"eks.amazonaws.com\"}}]}" }
}

override_resource {
  target = aws_kms_key.secrets[0]
  values = { arn = "arn:aws:kms:eu-central-1:111111111111:key/aaaaaaaa-0000-0000-0000-000000000001", key_id = "aaaaaaaa-0000-0000-0000-000000000001" }
}

override_resource {
  target = aws_kms_key.logs[0]
  values = { arn = "arn:aws:kms:eu-central-1:111111111111:key/aaaaaaaa-0000-0000-0000-000000000002", key_id = "aaaaaaaa-0000-0000-0000-000000000002" }
}

override_resource {
  target = aws_launch_template.node["general"]
  values = { id = "lt-0123456789abcdef0", latest_version = 3 }
}

override_resource {
  target = aws_iam_role.cluster
  values = { arn = "arn:aws:iam::111111111111:role/workload/eks/platform-eks-apps-sandbox-cluster" }
}

override_resource {
  target = aws_iam_role.node
  values = { arn = "arn:aws:iam::111111111111:role/workload/eks/platform-eks-apps-sandbox-node" }
}

override_resource {
  target = aws_eks_cluster.this
  values = {
    arn        = "arn:aws:eks:eu-central-1:111111111111:cluster/platform-eks-apps-sandbox"
    endpoint   = "https://ABCDEF.gr7.eu-central-1.eks.amazonaws.com"
    vpc_config = { cluster_security_group_id = "sg-0aaaaaaaaaaaaaaaa" }
  }
}

variables {
  team                     = "platform"
  environment              = "sandbox"
  owner                    = "platform-team"
  name                     = "apps"
  kubernetes_version       = "1.34"
  subnet_ids               = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
  permissions_boundary_arn = "arn:aws:iam::111111111111:policy/tf-apply-boundary"
  node_groups = {
    general = { min_size = 1, max_size = 3, desired_size = 2 }
  }
}

run "created_keys_are_wired_to_cluster_and_log_group" {
  command = apply
  assert {
    condition     = one(aws_eks_cluster.this.encryption_config[0].provider).key_arn == aws_kms_key.secrets[0].arn
    error_message = "the cluster must use the module's secrets key"
  }
  assert {
    condition     = aws_cloudwatch_log_group.cluster.kms_key_id == aws_kms_key.logs[0].arn
    error_message = "the control-plane log group must use the module's logs key"
  }
  assert {
    condition     = output.secrets_kms_key_arn == aws_kms_key.secrets[0].arn && output.logs_kms_key_arn == aws_kms_key.logs[0].arn
    error_message = "outputs must expose the keys in use"
  }
}

run "cluster_role_may_use_exactly_the_secrets_key" {
  command = apply
  assert {
    condition     = data.aws_iam_policy_document.cluster_kms.statement[0].resources == toset([aws_kms_key.secrets[0].arn]) && data.aws_iam_policy_document.cluster_kms.statement[0].effect == "Allow"
    error_message = "the cluster role's KMS permission must name only the secrets key"
  }
  assert {
    condition     = !contains(tolist(data.aws_iam_policy_document.cluster_kms.statement[0].actions), "kms:*") && !contains(tolist(data.aws_iam_policy_document.cluster_kms.statement[0].actions), "kms:ScheduleKeyDeletion")
    error_message = "use of the key only, never administration"
  }
}

run "cluster_uses_the_cluster_role_and_nodes_the_node_role" {
  command = apply
  assert {
    condition     = aws_eks_cluster.this.role_arn == aws_iam_role.cluster.arn && one([for g in aws_eks_node_group.this : g.node_role_arn]) == aws_iam_role.node.arn
    error_message = "role wiring"
  }
  assert {
    condition     = aws_eks_node_group.this["general"].cluster_name == aws_eks_cluster.this.name && aws_eks_addon.coredns.cluster_name == aws_eks_cluster.this.name
    error_message = "node groups and add-ons belong to this cluster"
  }
}

run "node_group_pins_its_launch_template" {
  command = apply
  assert {
    condition     = aws_eks_node_group.this["general"].launch_template[0].id == aws_launch_template.node["general"].id && aws_eks_node_group.this["general"].launch_template[0].version == tostring(aws_launch_template.node["general"].latest_version)
    error_message = "the node group must use the launch template and its latest version (so a template change rolls the nodes)"
  }
}

run "published_values_match_the_resources" {
  command = apply
  assert {
    condition     = aws_ssm_parameter.this["cluster_name"].value == aws_eks_cluster.this.name && aws_ssm_parameter.this["cluster_arn"].value == aws_eks_cluster.this.arn && aws_ssm_parameter.this["cluster_endpoint"].value == aws_eks_cluster.this.endpoint
    error_message = "each SSM parameter must carry the matching attribute"
  }
  assert {
    condition     = aws_ssm_parameter.this["cluster_security_group_id"].value == "sg-0aaaaaaaaaaaaaaaa" && aws_ssm_parameter.this["node_role_arn"].value == aws_iam_role.node.arn
    error_message = "security group and node role must be published"
  }
  assert {
    condition     = join(",", output.ssm_parameter_names) == "/platform/eks/sandbox/apps/cluster_arn,/platform/eks/sandbox/apps/cluster_endpoint,/platform/eks/sandbox/apps/cluster_name,/platform/eks/sandbox/apps/cluster_security_group_id,/platform/eks/sandbox/apps/node_role_arn"
    error_message = "parameter names follow /<team>/<service>/<env>/<name>/<attribute>"
  }
}
