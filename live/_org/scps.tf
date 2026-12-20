module "scp_catalog" {
  source = "../../modules/org/scp-catalog"

  # The pipeline roles of the security account and of the member accounts with an alerts stack maintain the us-east-1 alert rules/topic/key
  # (events and SNS are not global services).
  region_exempt_principal_arns = [for n in toset(concat([var.delegated_admin_account], var.alert_member_accounts)) : "arn:aws:iam::${module.account[n].id}:role/tf-apply"]
}

locals {
  scp_root_id   = aws_organizations_organization.this.roots[0].id
  scp_canary_id = module.account[var.scp_canary_account].id

  # Where each SCP finally lives, by scope.
  # Labels are static (ids of new resources are unknown at plan time and cannot be for_each keys).
  scp_final_targets = {
    root         = { root = local.scp_root_id }
    prod_ou      = { prod_ou = module.ou.ou_ids["prod"] }
    nonprod_ou   = { nonprod_ou = module.ou.ou_ids["non-prod"] }
    pci_accounts = { for n, a in var.accounts : "account-${n}" => module.account[n].id if a.pci_scope }
  }
  scp_canary = { canary = local.scp_canary_id }

  scp_staged = { for name, p in module.scp_catalog.policies : name => {
    description = p.description
    content     = p.content
    targets = {
      off    = {}
      canary = local.scp_canary
      nonprod = (
        p.scope == "root" ? merge(local.scp_canary, local.scp_final_targets["nonprod_ou"]) :
        p.scope == "nonprod_ou" ? local.scp_final_targets["nonprod_ou"] : local.scp_canary
      )
      full = local.scp_final_targets[p.scope]
    }[var.scp_stage[name]]
  } }
}

module "scp" {
  source     = "../../modules/org/scp"
  policies   = local.scp_staged
  depends_on = [aws_organizations_organization.this]
}

output "scp_attachments" {
  description = "policy -> targets it is attached to right now"
  value       = module.scp.attachments
}
