locals {
  zones = {
    # Control plane: org stack + tooling's own state. Only these two accounts.
    org = { allowed_account_ids = [var.management_account_id, var.tooling_account_id], allowed_org_paths = [] }
    # Workload zones: every account under the OU, present and future, without editing policy.
    nonprod = { allowed_account_ids = [], allowed_org_paths = ["${var.org_id}/${var.root_id}/${var.ou_ids["non-prod"]}/*"] }
    prod    = { allowed_account_ids = [], allowed_org_paths = ["${var.org_id}/${var.root_id}/${var.ou_ids["prod"]}/*"] }
  }
}

module "state" {
  for_each = local.zones
  source   = "../../../../modules/state/backend"
  providers = {
    aws         = aws
    aws.replica = aws.replica
  }

  name                = "${var.name_prefix}-${each.key}-${var.tooling_account_id}"
  replica_name        = "${var.name_prefix}-${each.key}-${var.tooling_account_id}-replica"
  org_id              = var.org_id
  allowed_account_ids = each.value.allowed_account_ids
  allowed_org_paths   = each.value.allowed_org_paths
  alarm_actions       = var.alarm_actions
  tags                = { zone = each.key, "managed-by" = "terraform" }
}
