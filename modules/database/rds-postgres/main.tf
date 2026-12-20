locals {
  identifier = "${var.team}-${var.service}-${var.name}-${var.environment}"
  use_kms    = var.kms_key_arn != null
  is_prod    = var.environment == "prod"
  is_pci     = var.data_classification == "pci"
  multi_az   = coalesce(var.multi_az, local.is_prod)
  family     = "postgres${var.engine_major_version}"
  port       = 5432
  ssm_prefix = "/${var.team}/${var.service}/${var.environment}/${var.name}"
  tags = merge(var.tags, {
    team         = var.team
    service      = var.service
    env          = var.environment
    owner        = var.owner
    "managed-by" = "terraform"
  })
}

resource "aws_db_subnet_group" "this" {
  name        = local.identifier
  description = "Data-tier subnets for ${local.identifier}"
  subnet_ids  = var.subnet_ids
  tags        = local.tags
}

resource "aws_security_group" "this" {
  name        = "${local.identifier}-db"
  description = "PostgreSQL ${local.identifier}: ingress only from named security groups, no egress"
  vpc_id      = var.vpc_id
  tags        = merge(local.tags, { Name = "${local.identifier}-db" })

  lifecycle {
    create_before_destroy = true
  }
}

# Ingress from named security groups only (never a CIDR). No egress rule: a database initiates no connections, and Terraform
# removes the default allow-all egress rule of a security group it creates.
resource "aws_vpc_security_group_ingress_rule" "client" {
  for_each                     = toset(var.allowed_security_group_ids)
  security_group_id            = aws_security_group.this.id
  referenced_security_group_id = each.value
  ip_protocol                  = "tcp"
  from_port                    = local.port
  to_port                      = local.port
  description                  = "PostgreSQL from ${each.value}"
  tags                         = local.tags
}

resource "aws_db_parameter_group" "this" {
  name_prefix = "${local.identifier}-"
  family      = local.family
  description = "TLS-only PostgreSQL ${var.engine_major_version} for ${local.identifier}"
  tags        = local.tags

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }
  parameter {
    name  = "log_connections"
    value = "1"
  }
  parameter {
    name  = "log_disconnections"
    value = "1"
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_db_instance" "this" {
  #checkov:skip=CKV_AWS_118:Enhanced Monitoring needs an IAM role; the pipeline may create roles only under the workload path with the permissions boundary, so the module offers Performance Insights and exported logs instead (docs/EXCEPTIONS.md)
  #checkov:skip=CKV2_AWS_30:Query logging is a per-team tuning decision (log_min_duration_statement); connections and disconnections are logged by the parameter group
  identifier = local.identifier
  engine     = "postgres"
  # A major version only: AWS picks the current minor version and auto_minor_version_upgrade keeps it patched.
  engine_version = var.engine_major_version
  instance_class = var.instance_class

  db_name  = var.database_name
  username = var.master_username
  # The password is created and rotated by RDS in Secrets Manager; it is never an input, never in the plan, never in outputs.
  manage_master_user_password   = true
  master_user_secret_kms_key_id = var.kms_key_arn

  allocated_storage     = var.allocated_storage_gb
  max_allocated_storage = var.max_allocated_storage_gb
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = var.kms_key_arn

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.this.id]
  parameter_group_name   = aws_db_parameter_group.this.name
  port                   = local.port
  publicly_accessible    = false # not an input: there is no way to expose the instance through this module
  multi_az               = local.multi_az

  iam_database_authentication_enabled = true
  auto_minor_version_upgrade          = true
  copy_tags_to_snapshot               = true

  backup_retention_period   = var.backup_retention_days
  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = false
  final_snapshot_identifier = "${local.identifier}-final"

  performance_insights_enabled    = true
  performance_insights_kms_key_id = var.kms_key_arn
  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]

  apply_immediately = false
  tags              = local.tags

  lifecycle {
    precondition {
      condition     = !local.is_pci || local.use_kms
      error_message = "data_classification = \"pci\" requires kms_key_arn (customer-managed key); the AWS-managed key is not accepted for cardholder data."
    }
    precondition {
      condition     = !(local.is_prod || local.is_pci) || local.multi_az
      error_message = "prod and pci databases must be Multi-AZ (multi_az = true or null)."
    }
    precondition {
      condition     = !(local.is_prod || local.is_pci) || var.deletion_protection
      error_message = "deletion_protection must stay true in prod and for pci databases."
    }
    precondition {
      condition     = !local.is_pci || var.backup_retention_days >= 14
      error_message = "pci databases need backup_retention_days >= 14."
    }
    precondition {
      condition     = length(local.identifier) <= 63
      error_message = "The identifier <team>-<service>-<name>-<environment> must be at most 63 characters; shorten team, service or name."
    }
  }
}

# RDS creates /aws/rds/instance/<identifier>/<log type> itself; this keeps them for a bounded, stated time instead of forever.
resource "aws_cloudwatch_log_group" "exported" {
  #checkov:skip=CKV_AWS_158:The log groups are encrypted with the default CloudWatch Logs service key; a customer-managed key for exported logs is a per-account decision not offered by this module
  for_each          = toset(["postgresql", "upgrade"])
  name              = "/aws/rds/instance/${local.identifier}/${each.key}"
  retention_in_days = var.log_retention_days
  tags              = local.tags
}

resource "aws_ssm_parameter" "this" {
  #checkov:skip=CKV2_AWS_34:Values are an endpoint, port, name and ARNs, not secrets; consumers read them without KMS permissions. The password lives only in Secrets Manager (master_secret_arn).
  for_each = var.publish_to_ssm ? {
    endpoint          = aws_db_instance.this.address
    port              = tostring(aws_db_instance.this.port)
    db_name           = var.database_name
    instance_arn      = aws_db_instance.this.arn
    master_secret_arn = aws_db_instance.this.master_user_secret[0].secret_arn
  } : {}
  name  = "${local.ssm_prefix}/${each.key}"
  type  = "String"
  value = each.value
  tags  = local.tags
}
