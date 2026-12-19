resource "aws_organizations_account" "this" {
  name      = var.name
  email     = var.email
  parent_id = var.env_to_ou_id[var.environment]
  role_name = var.role_name

  # Accounts are near-irreversible: never close on destroy, and block destroy outright (ADR 0001).
  close_on_deletion          = false
  iam_user_access_to_billing = "DENY"

  tags = merge(var.tags, {
    env           = var.environment
    owner         = var.owner
    "cost-center" = var.cost_center
    "pci-scope"   = tostring(var.pci_scope)
    "managed-by"  = "terraform"
  })

  lifecycle {
    prevent_destroy = true
    # Creation-only attributes; changing them would otherwise try to replace the account.
    ignore_changes = [role_name, iam_user_access_to_billing]
  }
}
