# Centralized root access management (ADR 0008): member accounts have no root password/MFA to protect;
# privileged root tasks use short-lived sts:AssumeRoot sessions from the management / delegated account.
resource "aws_iam_organizations_features" "root_access" {
  count = var.root_access_management_enabled ? 1 : 0

  enabled_features = ["RootCredentialsManagement", "RootSessions"]

  # RootCredentialsManagement needs trusted access for iam.amazonaws.com, which the organization resource already grants.
  depends_on = [aws_organizations_organization.this]

  lifecycle {
    prevent_destroy = true
    precondition {
      condition     = contains(var.service_access_principals, "iam.amazonaws.com")
      error_message = "Root access management needs trusted access for iam.amazonaws.com in service_access_principals."
    }
  }
}
