variable "team" {
  description = "Owning team (the folder name under live/<env>/<account>/). Prefixes every name and is the first segment of the SSM path."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,28}[a-z0-9]$", var.team))
    error_message = "team must match ^[a-z][a-z0-9-]{1,28}[a-z0-9]$ (lower case, digits, hyphen)."
  }
  validation {
    condition     = !contains(["network", "baseline", "tooling", "security", "log-archive", "access", "shared", "platform", "admin", "root", "org", "aws", "ssm"], var.team)
    error_message = "team is a reserved name (platform layers and AWS-reserved prefixes cannot be team names)."
  }
}

variable "service" {
  description = "Service the database belongs to; second segment of the identifier and of the SSM path."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,28}[a-z0-9]$", var.service))
    error_message = "service must match ^[a-z][a-z0-9-]{1,28}[a-z0-9]$."
  }
}

variable "environment" {
  description = "Environment of the account the stack is deployed to. `prod` forces Multi-AZ and deletion protection."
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
  description = "Short purpose of the database (for example orders). Last part of the identifier; also the resource segment of the SSM parameter names."
  type        = string
  default     = "db"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,20}[a-z0-9]$", var.name))
    error_message = "name must match ^[a-z][a-z0-9-]{0,20}[a-z0-9]$."
  }
}

variable "data_classification" {
  description = "internal | confidential | pci. `pci` requires kms_key_arn (customer-managed key), backups of at least 14 days, Multi-AZ and deletion protection."
  type        = string
  default     = "internal"

  validation {
    condition     = contains(["internal", "confidential", "pci"], var.data_classification)
    error_message = "data_classification must be internal, confidential or pci."
  }
}

variable "vpc_id" {
  description = "VPC the database lives in."
  type        = string

  validation {
    condition     = can(regex("^vpc-[0-9a-f]{8,17}$", var.vpc_id))
    error_message = "vpc_id must look like vpc-0123456789abcdef0."
  }
}

variable "subnet_ids" {
  description = "Private (data-tier) subnets for the DB subnet group, in at least two availability zones. The instance is never publicly accessible, whatever the subnets."
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) >= 2 && alltrue([for s in var.subnet_ids : can(regex("^subnet-[0-9a-f]{8,17}$", s))])
    error_message = "subnet_ids needs at least two subnet ids (subnet-...)."
  }
}

variable "allowed_security_group_ids" {
  description = "Security groups (for example the application's) that may connect on the database port. The module creates no CIDR rules and no egress rule; with an empty list nothing can connect."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for s in var.allowed_security_group_ids : can(regex("^sg-[0-9a-f]{8,17}$", s))])
    error_message = "allowed_security_group_ids must be security group ids (sg-...)."
  }
}

variable "kms_key_arn" {
  description = "Customer-managed KMS key for storage, Performance Insights and the master-user secret. Null uses the AWS-managed aws/rds and aws/secretsmanager keys (still encrypted). The key policy must allow RDS and Secrets Manager; this module does not manage keys. Required for data_classification = pci."
  type        = string
  default     = null

  validation {
    condition     = var.kms_key_arn == null || can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/[0-9a-f-]+$", coalesce(var.kms_key_arn, "x")))
    error_message = "kms_key_arn must be a KMS key ARN (arn:aws:kms:<region>:<account>:key/<id>), not an alias."
  }
}

variable "engine_major_version" {
  description = "PostgreSQL major version. AWS picks the current minor version; minor upgrades are automatic (auto_minor_version_upgrade). The parameter-group family is derived from it."
  type        = string
  default     = "16"

  validation {
    condition     = can(regex("^(13|14|15|16|17|18)$", var.engine_major_version))
    error_message = "engine_major_version must be a PostgreSQL major version supported by the module: 13 to 18."
  }
}

variable "instance_class" {
  description = "DB instance class."
  type        = string
  default     = "db.t4g.small"

  validation {
    condition     = can(regex("^db\\.[a-z0-9]+\\.[a-z0-9]+$", var.instance_class))
    error_message = "instance_class must look like db.t4g.small."
  }
}

variable "allocated_storage_gb" {
  description = "Initial storage in GiB (gp3)."
  type        = number
  default     = 20

  validation {
    condition     = var.allocated_storage_gb >= 20 && var.allocated_storage_gb <= 65536 && var.allocated_storage_gb == floor(var.allocated_storage_gb)
    error_message = "allocated_storage_gb must be a whole number between 20 and 65536."
  }
}

variable "max_allocated_storage_gb" {
  description = "Upper bound for storage autoscaling in GiB (a full disk is an outage). Must be greater than allocated_storage_gb."
  type        = number
  default     = 100

  validation {
    condition     = var.max_allocated_storage_gb > var.allocated_storage_gb && var.max_allocated_storage_gb <= 65536 && var.max_allocated_storage_gb == floor(var.max_allocated_storage_gb)
    error_message = "max_allocated_storage_gb must be a whole number greater than allocated_storage_gb and at most 65536."
  }
}

variable "database_name" {
  description = "Name of the initial database."
  type        = string
  default     = "app"

  validation {
    condition     = can(regex("^[a-z][a-z0-9_]{0,62}$", var.database_name))
    error_message = "database_name must match ^[a-z][a-z0-9_]{0,62}$."
  }
}

variable "master_username" {
  description = "Master user name. The password is generated and rotated by RDS in Secrets Manager (manage_master_user_password); it never passes through Terraform variables or state inputs."
  type        = string
  default     = "dbadmin"

  validation {
    condition     = can(regex("^[a-z][a-z0-9_]{2,62}$", var.master_username)) && !contains(["admin", "rdsadmin", "postgres", "root", "user"], var.master_username)
    error_message = "master_username must match ^[a-z][a-z0-9_]{2,62}$ and must not be a reserved name (admin, rdsadmin, postgres, root, user)."
  }
}

variable "multi_az" {
  description = "Standby in a second availability zone. Null means: true in prod, false elsewhere. Prod and pci databases must be Multi-AZ (precondition)."
  type        = bool
  default     = null
}

variable "backup_retention_days" {
  description = "Automated backup retention (7 to 35 days). pci requires at least 14."
  type        = number
  default     = 14

  validation {
    condition     = var.backup_retention_days >= 7 && var.backup_retention_days <= 35 && var.backup_retention_days == floor(var.backup_retention_days)
    error_message = "backup_retention_days must be a whole number between 7 and 35."
  }
}

variable "deletion_protection" {
  description = "Block deletion of the instance. Must stay true in prod and for pci (precondition); non-production databases may turn it off to be removed by a reviewed change. A final snapshot is always taken."
  type        = bool
  default     = true
}

variable "log_retention_days" {
  description = "Retention of the exported PostgreSQL logs in CloudWatch Logs (RDS creates the log groups itself)."
  type        = number
  default     = 365

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.log_retention_days)
    error_message = "log_retention_days must be a value CloudWatch Logs accepts."
  }
}

variable "publish_to_ssm" {
  description = "Publish connection details (endpoint, port, database name, instance ARN and the ARN of the master secret; NEVER the password) to SSM Parameter Store under /<team>/<service>/<environment>/<name>/<attribute>."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Extra tags. The module always sets team, service, env, owner and managed-by, and those cannot be overridden."
  type        = map(string)
  default     = {}
}
