output "cluster_name" {
  description = "Name of the cluster: <team>-<service>-<name>-<environment>."
  value       = aws_eks_cluster.this.name
}

output "cluster_arn" {
  description = "ARN of the cluster."
  value       = aws_eks_cluster.this.arn
}

output "cluster_endpoint" {
  description = "Kubernetes API endpoint. Private (reachable from the VPC and attached networks) unless endpoint_public_access is true."
  value       = aws_eks_cluster.this.endpoint
}

output "cluster_security_group_id" {
  description = "EKS-managed cluster security group (shared by the control plane and managed nodes). Reference it, for example, to allow nodes to reach a database security group."
  value       = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
}

output "node_role_arn" {
  description = "ARN of the node IAM role. Workloads do not use it: they get their own roles through EKS Pod Identity (see modules/iam/service-role)."
  value       = aws_iam_role.node.arn
}

output "cluster_role_arn" {
  description = "ARN of the cluster (control-plane) IAM role."
  value       = aws_iam_role.cluster.arn
}

output "secrets_kms_key_arn" {
  description = "Key that envelope-encrypts Kubernetes Secrets (created here or supplied)."
  value       = local.secrets_key_arn
}

output "logs_kms_key_arn" {
  description = "Key that encrypts the control-plane log group (created here or supplied)."
  value       = local.logs_key_arn
}

output "log_group_name" {
  description = "CloudWatch Logs group with the api, audit, authenticator, controllerManager and scheduler logs."
  value       = aws_cloudwatch_log_group.cluster.name
}

output "node_group_names" {
  description = "Names of the managed node groups."
  value       = sort(keys(aws_eks_node_group.this))
}

output "ssm_parameter_names" {
  description = "Names of the SSM parameters that were published (empty when publish_to_ssm is false)."
  value       = sort([for p in aws_ssm_parameter.this : p.name])
}
