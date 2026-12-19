output "ou_ids" {
  value = module.ou.ou_ids
}

# Stable contract consumed by later phases (assume-role bootstrap, baseline, CI role scoping).
output "accounts" {
  value = {
    for name, a in module.account : name => {
      id              = a.id
      arn             = a.arn
      environment     = a.environment
      ou_id           = a.ou_id
      access_role_arn = a.access_role_arn
    }
  }
}

# Inputs for the state stack (Phase 2): trust-zone paths are built from these.
output "organization_id" {
  value = aws_organizations_organization.this.id
}

output "root_id" {
  value = aws_organizations_organization.this.roots[0].id
}

output "management_account_id" {
  value = aws_organizations_organization.this.master_account_id
}

output "organization_arn" {
  description = "Principal for the TGW resource share (live/shared/network/tgw)."
  value       = aws_organizations_organization.this.arn
}
