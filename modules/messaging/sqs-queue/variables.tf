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
  description = "Service the queue belongs to; second segment of the queue name and of the SSM path."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,28}[a-z0-9]$", var.service))
    error_message = "service must match ^[a-z][a-z0-9-]{1,28}[a-z0-9]$."
  }
}

variable "environment" {
  description = "Environment of the account the stack is deployed to."
  type        = string

  validation {
    condition     = contains(["sandbox", "test", "staging", "prod"], var.environment)
    error_message = "environment must be one of sandbox, test, staging, prod."
  }
}

variable "owner" {
  description = "Accountable owner (a team alias or mailbox, no personal data). Becomes the `owner` tag, which the organization tag policy and cost allocation use."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9@._-]{1,62}$", var.owner))
    error_message = "owner must be 2-63 characters of a-z, 0-9, @ . _ - and start with a letter or digit."
  }
}

variable "name" {
  description = "Short purpose of the queue (for example orders). Last part of the queue name; also the resource segment of the SSM parameter names."
  type        = string
  default     = "queue"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,20}[a-z0-9]$", var.name))
    error_message = "name must match ^[a-z][a-z0-9-]{0,20}[a-z0-9]$."
  }
}

variable "data_classification" {
  description = "internal | confidential | pci. `pci` requires kms_key_arn (customer-managed key); SQS-managed encryption is not accepted for cardholder data."
  type        = string
  default     = "internal"

  validation {
    condition     = contains(["internal", "confidential", "pci"], var.data_classification)
    error_message = "data_classification must be internal, confidential or pci."
  }
}

variable "kms_key_arn" {
  description = "Customer-managed KMS key for both queues. Null uses SQS-managed encryption (SSE-SQS). The key policy must allow producers and consumers; this module does not manage keys."
  type        = string
  default     = null

  validation {
    condition     = var.kms_key_arn == null || can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/[0-9a-f-]+$", coalesce(var.kms_key_arn, "x")))
    error_message = "kms_key_arn must be a KMS key ARN (arn:aws:kms:<region>:<account>:key/<id>), not an alias."
  }
}

variable "max_receive_count" {
  description = "Receives of one message before it moves to the dead-letter queue. Low enough that a poison message does not loop for long, high enough to ride out transient consumer failures."
  type        = number
  default     = 5

  validation {
    condition     = var.max_receive_count >= 2 && var.max_receive_count <= 20 && var.max_receive_count == floor(var.max_receive_count)
    error_message = "max_receive_count must be a whole number between 2 and 20 (1 would dead-letter on the first retry; above 20 a poison message loops too long)."
  }
}

variable "message_retention_seconds" {
  description = "How long the main queue keeps a message (60 s to 14 days)."
  type        = number
  default     = 345600 # 4 days

  validation {
    condition     = var.message_retention_seconds >= 60 && var.message_retention_seconds <= 1209600
    error_message = "message_retention_seconds must be between 60 and 1209600 (14 days)."
  }
}

variable "dlq_message_retention_seconds" {
  description = "How long the dead-letter queue keeps a message. Must be at least message_retention_seconds, because the retention clock of a moved message does not restart."
  type        = number
  default     = 1209600 # 14 days

  validation {
    condition     = var.dlq_message_retention_seconds >= 60 && var.dlq_message_retention_seconds <= 1209600
    error_message = "dlq_message_retention_seconds must be between 60 and 1209600 (14 days)."
  }
  validation {
    condition     = var.dlq_message_retention_seconds >= var.message_retention_seconds
    error_message = "dlq_message_retention_seconds must be >= message_retention_seconds (a moved message keeps its original enqueue time and would expire early)."
  }
}

variable "visibility_timeout_seconds" {
  description = "Visibility timeout of the main queue. Set it to at least six times the consumer's processing time."
  type        = number
  default     = 30

  validation {
    condition     = var.visibility_timeout_seconds >= 0 && var.visibility_timeout_seconds <= 43200
    error_message = "visibility_timeout_seconds must be between 0 and 43200 (12 hours)."
  }
}

variable "receive_wait_time_seconds" {
  description = "Long-polling wait of the main queue (0 = short polling)."
  type        = number
  default     = 10

  validation {
    condition     = var.receive_wait_time_seconds >= 0 && var.receive_wait_time_seconds <= 20
    error_message = "receive_wait_time_seconds must be between 0 and 20."
  }
}

variable "publish_to_ssm" {
  description = "Publish queue URL and ARNs (never secrets) to SSM Parameter Store under /<team>/<service>/<environment>/<name>/<attribute>."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Extra tags. The module always sets team, service, env, owner and managed-by, and those cannot be overridden."
  type        = map(string)
  default     = {}
}
