# Per-region detection services in the delegated-admin (security) account; instantiate once per allowed region.
data "aws_region" "this" {}

locals {
  tags = merge(var.tags, { "managed-by" = "terraform" })
}

# ---- GuardDuty ----
resource "aws_guardduty_detector" "this" {
  enable                       = true
  finding_publishing_frequency = "FIFTEEN_MINUTES"
  tags                         = local.tags
}

resource "aws_guardduty_organization_configuration" "this" {
  count                            = var.guardduty_organization_enabled ? 1 : 0
  detector_id                      = aws_guardduty_detector.this.id
  auto_enable_organization_members = "ALL"
}

resource "aws_guardduty_organization_configuration_feature" "s3" {
  count       = var.guardduty_s3_protection && var.guardduty_organization_enabled ? 1 : 0
  detector_id = aws_guardduty_detector.this.id
  name        = "S3_DATA_EVENTS"
  auto_enable = "ALL"
  depends_on  = [aws_guardduty_organization_configuration.this]
}

# ---- Security Hub ----
resource "aws_securityhub_account" "this" {
  count                    = var.securityhub_enabled ? 1 : 0
  enable_default_standards = false
  auto_enable_controls     = true
}

resource "aws_securityhub_organization_configuration" "this" {
  count       = var.securityhub_enabled ? 1 : 0
  auto_enable = true
  # Members get the DEFAULT standards (AWS Foundational). The PCI DSS subscription below covers ONLY this (security) account:
  # enabling PCI DSS in member accounts needs Security Hub Central Configuration (open item in docs/EXCEPTIONS.md section 6), until then
  # PCI-scope accounts must subscribe themselves.
  auto_enable_standards = "DEFAULT"
  depends_on            = [aws_securityhub_account.this]
}

resource "aws_securityhub_standards_subscription" "this" {
  for_each      = var.securityhub_enabled ? toset(var.securityhub_standards) : toset([])
  standards_arn = "arn:aws:securityhub:${data.aws_region.this.region}::standards/${each.key}"
  depends_on    = [aws_securityhub_account.this]
}

# ---- IAM Access Analyzer ----
resource "aws_accessanalyzer_analyzer" "org" {
  count         = var.access_analyzer_enabled ? 1 : 0
  analyzer_name = "org-analyzer"
  type          = "ORGANIZATION"
  tags          = local.tags
}
