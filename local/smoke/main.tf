terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

variable "endpoint" { type = string }

provider "aws" {
  region                      = "us-east-1"
  access_key                  = "test" # dummy value for emulator only
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
  s3_use_path_style           = true
  endpoints {
    organizations = var.endpoint
    iam           = var.endpoint
    sts           = var.endpoint
    s3            = var.endpoint
    ec2           = var.endpoint
  }
}

# Smoke test of the exact shape Phase 1 needs: org -> 2 OUs -> account in OU -> SCP attached.
resource "aws_organizations_organization" "this" {
  feature_set                   = "ALL"
  enabled_policy_types          = ["SERVICE_CONTROL_POLICY"]
  aws_service_access_principals = ["cloudtrail.amazonaws.com"]
}

locals {
  ous = toset(["prod", "non-prod"])
  accounts = {
    prod-core = "prod"
    staging   = "non-prod"
    sandbox   = "non-prod"
    test      = "non-prod"
  }
}

resource "aws_organizations_organizational_unit" "ou" {
  for_each  = local.ous
  name      = each.key
  parent_id = aws_organizations_organization.this.roots[0].id
}

resource "aws_organizations_account" "acct" {
  for_each          = local.accounts
  name              = each.key
  email             = "aws+${each.key}@ztask.com"
  parent_id         = aws_organizations_organizational_unit.ou[each.value].id
  close_on_deletion = false
  role_name         = "OrganizationAccountAccessRole"
}

resource "aws_organizations_policy" "deny_leave_org" {
  name = "deny-leave-org"
  type = "SERVICE_CONTROL_POLICY"
  content = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Deny", Action = "organizations:LeaveOrganization", Resource = "*" }]
  })
}

resource "aws_organizations_policy_attachment" "prod" {
  policy_id = aws_organizations_policy.deny_leave_org.id
  target_id = aws_organizations_organizational_unit.ou["prod"].id
}

output "account_parents" {
  value = { for k, a in aws_organizations_account.acct : k => a.parent_id }
}
output "ou_ids" {
  value = { for k, o in aws_organizations_organizational_unit.ou : k => o.id }
}
