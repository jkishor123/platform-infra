mock_provider "aws" {
  mock_data "aws_region" {
    defaults = { region = "eu-central-1", name = "eu-central-1" }
  }
}

run "guardduty_enabled_for_all_members_with_s3_protection" {
  command = apply
  assert {
    condition     = aws_guardduty_detector.this.enable && aws_guardduty_organization_configuration.this[0].auto_enable_organization_members == "ALL"
    error_message = "GuardDuty on, auto-enable for ALL members (new accounts included)"
  }
  assert {
    condition     = aws_guardduty_organization_configuration_feature.s3[0].name == "S3_DATA_EVENTS" && aws_guardduty_organization_configuration_feature.s3[0].auto_enable == "ALL"
    error_message = "S3 protection for all members"
  }
}

run "securityhub_subscribes_pci_v4_and_foundational_only" {
  command = apply
  assert {
    condition     = toset(keys(aws_securityhub_standards_subscription.this)) == toset(["aws-foundational-security-best-practices/v/1.0.0", "pci-dss/v/4.0.1"])
    error_message = "exactly foundational + PCI DSS v4.0.1 (no v3.2.1)"
  }
  assert {
    condition     = aws_securityhub_standards_subscription.this["pci-dss/v/4.0.1"].standards_arn == "arn:aws:securityhub:eu-central-1::standards/pci-dss/v/4.0.1"
    error_message = "standard ARN must be regional"
  }
  assert {
    condition     = aws_securityhub_organization_configuration.this[0].auto_enable && !aws_securityhub_account.this[0].enable_default_standards
    error_message = "new members auto-enabled, default standards not silently subscribed"
  }
}

run "access_analyzer_is_organization_scoped" {
  command = apply
  assert {
    condition     = aws_accessanalyzer_analyzer.org[0].type == "ORGANIZATION"
    error_message = "organization-level analyzer (zone of trust = the org)"
  }
}

run "s3_protection_can_be_turned_off" {
  command = apply
  variables {
    guardduty_s3_protection = false
  }
  assert {
    condition     = length(aws_guardduty_organization_configuration_feature.s3) == 0
    error_message = "feature must be optional"
  }
}

run "access_analyzer_switch_off_creates_nothing" {
  command = apply
  variables {
    access_analyzer_enabled = false
  }
  assert {
    condition     = length(aws_accessanalyzer_analyzer.org) == 0
    error_message = "no analyzer when switched off"
  }
}

run "securityhub_switch_off_creates_nothing" {
  command = apply
  variables {
    securityhub_enabled = false
  }
  assert {
    condition     = length(aws_securityhub_account.this) == 0 && length(aws_securityhub_organization_configuration.this) == 0 && length(aws_securityhub_standards_subscription.this) == 0
    error_message = "no Security Hub resources when switched off"
  }
}

run "guardduty_org_switch_off_creates_no_org_configuration" {
  command = apply
  variables {
    guardduty_organization_enabled = false
  }
  assert {
    condition     = length(aws_guardduty_organization_configuration.this) == 0 && length(aws_guardduty_organization_configuration_feature.s3) == 0 && aws_guardduty_detector.this.enable
    error_message = "detector stays on; only the org-wide enrolment is skipped"
  }
}
