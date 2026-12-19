variable "allowed_regions" {
  description = "Regions workloads may use. Global services are exempt via NotAction."
  type        = list(string)
  default     = ["eu-central-1", "eu-west-3"]
  validation {
    condition     = length(var.allowed_regions) > 0 && alltrue([for r in var.allowed_regions : can(regex("^[a-z]{2}-[a-z]+-[0-9]$", r))])
    error_message = "allowed_regions must be a non-empty list of region names."
  }
}

variable "break_glass_principal_arns" {
  description = "ARN patterns (ArnLike) exempt from most denies: break-glass SSO role and the bootstrap role."
  type        = list(string)
  default = [
    "arn:aws:iam::*:role/aws-reserved/sso.amazonaws.com/*/AWSReservedSSO_BreakGlass_*",
    "arn:aws:iam::*:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_BreakGlass_*", # home region us-east-1 has no region segment
    "arn:aws:iam::*:role/OrganizationAccountAccessRole",
  ]
  validation {
    condition     = length(var.break_glass_principal_arns) > 0 && !contains(var.break_glass_principal_arns, "*")
    error_message = "Provide at least one specific break-glass pattern; a bare * would exempt everyone."
  }
}

variable "ci_apply_principal_arns" {
  description = "Pipeline apply roles; exempt ONLY from the account-protection deny (they configure it), never from the CI-identity protection."
  type        = list(string)
  default     = ["arn:aws:iam::*:role/tf-apply"]
}

variable "global_service_actions" {
  description = "Actions of global services exempt from the region restriction. Review against the current AWS list when changing."
  type        = list(string)
  default = [
    "iam:*", "organizations:*", "sts:*", "sso:*", "sso-directory:*", "identitystore:*", "account:*",
    "route53:*", "route53domains:*", "cloudfront:*", "waf:*", "wafv2:*", "globalaccelerator:*", "shield:*",
    "budgets:*", "ce:*", "cur:*", "billing:*", "payments:*", "tax:*", "freetier:*", "pricing:*",
    "support:*", "supportplans:*", "trustedadvisor:*", "health:*", "artifact:*", "networkmanager:*",
    "aws-portal:*", "consolidatedbilling:*", "invoicing:*", "notifications:*", "aws-marketplace:*", "ram:*", "cloudfront-keyvaluestore:*", "s3:GetBucketLocation", "s3:ListAllMyBuckets", "s3:GetAccountPublicAccessBlock", "s3:PutAccountPublicAccessBlock", "ec2:DescribeRegions",
  ]
}

variable "nonprod_allowed_instance_types" {
  description = "EC2 instance type patterns allowed in non-prod (StringNotLike deny)."
  type        = list(string)
  default     = ["t3.*", "t4g.*", "m6i.large", "m6i.xlarge", "c6i.large", "c6i.xlarge", "r6i.large"]
}

variable "region_exempt_principal_arns" {
  description = "Exact principals allowed to act outside allowed_regions in addition to break-glass. Used for the security-account pipeline role that maintains the us-east-1 alert rules (IAM/Organizations/sign-in events exist only there). Keep it to specific role ARNs in specific accounts."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for a in var.region_exempt_principal_arns : can(regex("^arn:aws:iam::[0-9]{12}:role/[A-Za-z0-9+=,.@_/-]+$", a))])
    error_message = "Use full role ARNs with a 12-digit account id (no wildcards): an exemption must name one role in one account."
  }
}
