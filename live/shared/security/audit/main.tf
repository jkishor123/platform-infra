# Runs in the shared-security account (delegated administrator, ADR 0007).
module "trail" {
  source = "../../../../modules/audit/org-trail"

  archive_bucket_name       = var.archive_bucket_name
  archive_kms_key_arn       = var.archive_kms_key_arn
  data_event_bucket_arns    = var.state_bucket_arns
  config_aggregator_enabled = var.config_aggregator_enabled
}

# Regional services: one instance per allowed region (the region SCP blocks every other region).
module "detection_eu_central_1" {
  source                         = "../../../../modules/audit/regional-detection"
  access_analyzer_enabled        = var.access_analyzer_enabled
  securityhub_enabled            = var.securityhub_enabled
  guardduty_organization_enabled = var.guardduty_organization_enabled
}

module "detection_eu_west_3" {
  source                         = "../../../../modules/audit/regional-detection"
  providers                      = { aws = aws.eu_west_3 }
  access_analyzer_enabled        = var.access_analyzer_enabled
  securityhub_enabled            = var.securityhub_enabled
  guardduty_organization_enabled = var.guardduty_organization_enabled
}
