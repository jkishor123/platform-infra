# MEMBER ACCOUNT alerts (ADR 0010): the same module as the management and security accounts, forwarding to the central bus.
# EventBridge sees only its own account, so every account that can be entered needs its own rules (root, OrganizationAccountAccessRole,
# break-glass, IAM credential creation, tampering with these rules). This stack is the pattern for the other member accounts: copy it,
# set ci.json, and add the account to `alert_member_accounts` in live/_org so the region SCP exempts its tf-apply role for us-east-1.
data "aws_caller_identity" "current" {}

locals {
  shared = jsondecode(file("${path.module}/../../../../network/shared-outputs.json"))
  bus    = var.central_event_bus_arn != null ? var.central_event_bus_arn : local.shared.central_event_bus_arn

  # The member pipeline role (modules/iam/github-oidc) may only create roles under /workload/ that carry tf-apply-boundary.
  forward_role_path     = "/workload/"
  forward_role_boundary = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/tf-apply-boundary"
}

module "alerts_global" {
  count                                 = var.enable_us_east_1 ? 1 : 0
  source                                = "../../../../modules/monitoring/security-alerts"
  providers                             = { aws = aws.us_east_1 }
  rule_scope                            = "global"
  alert_emails                          = var.alert_emails
  central_event_bus_arn                 = local.bus
  forward_role_path                     = local.forward_role_path
  forward_role_permissions_boundary_arn = local.forward_role_boundary
}

module "alerts_eu_central_1" {
  source                                = "../../../../modules/monitoring/security-alerts"
  rule_scope                            = "regional"
  alert_emails                          = var.alert_emails
  central_event_bus_arn                 = local.bus
  forward_role_path                     = local.forward_role_path
  forward_role_permissions_boundary_arn = local.forward_role_boundary
}

module "alerts_eu_west_3" {
  source                                = "../../../../modules/monitoring/security-alerts"
  providers                             = { aws = aws.eu_west_3 }
  rule_scope                            = "regional"
  alert_emails                          = var.alert_emails
  central_event_bus_arn                 = local.bus
  forward_role_path                     = local.forward_role_path
  forward_role_permissions_boundary_arn = local.forward_role_boundary
}
