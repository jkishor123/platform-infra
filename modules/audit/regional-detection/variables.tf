variable "securityhub_standards" {
  description = "Security Hub standards to enable in this region (ARN suffix after 'standards/'). PCI DSS v4.0.1 only (plan decision)."
  type        = list(string)
  default     = ["aws-foundational-security-best-practices/v/1.0.0", "pci-dss/v/4.0.1"]
}

variable "guardduty_s3_protection" {
  description = "GuardDuty S3 data-event protection for all member accounts."
  type        = bool
  default     = true
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "access_analyzer_enabled" {
  description = "Organization-level IAM Access Analyzer. Leave on; the switch exists because the emulators cannot create one (docs/spike/SUMMARY.md)."
  type        = bool
  default     = true
}

variable "securityhub_enabled" {
  description = "Security Hub with the PCI DSS / foundational standards. Leave on; the switch exists because Moto does not implement UpdateSecurityHubConfiguration (the provider then retries for minutes)."
  type        = bool
  default     = true
}

variable "guardduty_organization_enabled" {
  description = "Auto-enable GuardDuty for every organization member. Leave on; the switch exists because Moto does not implement UpdateOrganizationConfiguration."
  type        = bool
  default     = true
}
