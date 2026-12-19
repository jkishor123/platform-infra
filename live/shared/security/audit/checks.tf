# Emulator-only switches must never be off for a real account. A `check` warns in every plan (and CI shows it).
check "no_detection_switch_is_off" {
  assert {
    condition     = var.access_analyzer_enabled && var.securityhub_enabled && var.guardduty_organization_enabled && var.config_aggregator_enabled
    error_message = "A detection switch is OFF (access_analyzer/securityhub/guardduty_organization/config_aggregator). Only acceptable for emulator runs; remove the override before any real apply."
  }
}
