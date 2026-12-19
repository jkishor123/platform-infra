# Security services are administered from the shared-security account, not the management account (ADR 0007).
resource "aws_organizations_delegated_administrator" "this" {
  for_each          = toset(var.org_delegated_principals)
  account_id        = module.account[var.delegated_admin_account].id
  service_principal = each.key
  depends_on        = [aws_organizations_organization.this]
}

# GuardDuty and Security Hub designate their admin through their own REGIONAL APIs, once per allowed region.
resource "aws_guardduty_organization_admin_account" "eu_central_1" {
  provider         = aws.eu_central_1
  admin_account_id = module.account[var.delegated_admin_account].id
  depends_on       = [aws_organizations_organization.this]
}

resource "aws_guardduty_organization_admin_account" "eu_west_3" {
  provider         = aws.eu_west_3
  admin_account_id = module.account[var.delegated_admin_account].id
  depends_on       = [aws_organizations_organization.this]
}

resource "aws_securityhub_organization_admin_account" "eu_central_1" {
  provider         = aws.eu_central_1
  count            = var.delegate_securityhub ? 1 : 0
  admin_account_id = module.account[var.delegated_admin_account].id
  depends_on       = [aws_organizations_organization.this]
}

resource "aws_securityhub_organization_admin_account" "eu_west_3" {
  provider         = aws.eu_west_3
  count            = var.delegate_securityhub ? 1 : 0
  admin_account_id = module.account[var.delegated_admin_account].id
  depends_on       = [aws_organizations_organization.this]
}

# The hub Transit Gateway is shared with the organization through AWS RAM (ADR 0009). Without this, member accounts cannot attach VPCs.
resource "aws_ram_sharing_with_organization" "this" {
  count      = var.enable_ram_org_sharing ? 1 : 0
  depends_on = [aws_organizations_organization.this]
}
