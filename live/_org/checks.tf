check "securityhub_delegation_is_on" {
  assert {
    condition     = var.delegate_securityhub
    error_message = "delegate_securityhub is OFF: Security Hub has no delegated admin. Only acceptable for emulator runs."
  }
}

check "service_access_covers_the_security_services" {
  assert {
    condition     = alltrue([for p in ["cloudtrail.amazonaws.com", "config.amazonaws.com", "guardduty.amazonaws.com", "securityhub.amazonaws.com", "access-analyzer.amazonaws.com"] : contains(var.service_access_principals, p)])
    error_message = "service_access_principals is missing a security service principal. On an existing organization this list must be a superset of what is enabled today (docs/runbooks/org-import.md)."
  }
}

check "ram_org_sharing_is_on" {
  assert {
    condition     = var.enable_ram_org_sharing
    error_message = "enable_ram_org_sharing is OFF: the hub Transit Gateway cannot be shared with member accounts. Only acceptable for emulator runs."
  }
}

check "root_access_management" {
  assert {
    condition     = var.root_access_management_enabled
    error_message = "root_access_management_enabled=false: member accounts keep root credentials that must be vaulted by hand. Emulator runs only."
  }
}
