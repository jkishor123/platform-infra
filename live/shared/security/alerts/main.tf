locals {
  shared          = jsondecode(file("${path.module}/../../../../network/shared-outputs.json"))
  organization_id = var.organization_id != null ? var.organization_id : regex("organization/(o-[a-z0-9]+)$", local.shared.organization_arn)[0]
}

# us-east-1: account-wide rules + IAM / Organizations / sign-in rules
module "alerts_global" {
  source                   = "../../../../modules/monitoring/security-alerts"
  providers                = { aws = aws.us_east_1 }
  rule_scope               = "global"
  alert_emails             = var.alert_emails
  alarm_source_account_ids = var.alarm_source_account_ids
}

# each allowed workload region: account-wide rules + audit-service tampering
module "alerts_eu_central_1" {
  source                   = "../../../../modules/monitoring/security-alerts"
  rule_scope               = "regional"
  alert_emails             = var.alert_emails
  alarm_source_account_ids = var.alarm_source_account_ids
}

module "alerts_eu_west_3" {
  source                   = "../../../../modules/monitoring/security-alerts"
  providers                = { aws = aws.eu_west_3 }
  rule_scope               = "regional"
  alert_emails             = var.alert_emails
  alarm_source_account_ids = var.alarm_source_account_ids
}

# Central bus (eu-central-1): member accounts forward their alerts here, so security sees one stream.
module "central_bus" {
  source          = "../../../../modules/monitoring/central-bus"
  organization_id = local.organization_id
  sns_topic_arn   = module.alerts_eu_central_1.topic_arn
}
