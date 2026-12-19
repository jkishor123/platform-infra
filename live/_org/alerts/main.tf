# MANAGEMENT ACCOUNT alerts (ADR 0010 gap): Organizations API calls (SCP/OU changes), management-account root use and
# OrganizationAccountAccessRole / break-glass use are recorded in THIS account and EventBridge only sees its own account,
# so the rules in the security account cannot see them. Same module, same rules, forwarding to the central bus.
locals {
  shared = jsondecode(file("${path.module}/../../../network/shared-outputs.json"))
  bus    = var.central_event_bus_arn != null ? var.central_event_bus_arn : local.shared.central_event_bus_arn
}

module "alerts_global" {
  source                = "../../../modules/monitoring/security-alerts"
  providers             = { aws = aws.us_east_1 }
  rule_scope            = "global"
  alert_emails          = var.alert_emails
  central_event_bus_arn = local.bus
}

module "alerts_eu_central_1" {
  source                = "../../../modules/monitoring/security-alerts"
  rule_scope            = "regional"
  alert_emails          = var.alert_emails
  central_event_bus_arn = local.bus
}

module "alerts_eu_west_3" {
  source                = "../../../modules/monitoring/security-alerts"
  providers             = { aws = aws.eu_west_3 }
  rule_scope            = "regional"
  alert_emails          = var.alert_emails
  central_event_bus_arn = local.bus
}
