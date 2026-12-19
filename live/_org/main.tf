resource "aws_organizations_organization" "this" {
  feature_set                   = "ALL"
  enabled_policy_types          = var.enabled_policy_types
  aws_service_access_principals = var.service_access_principals

  # This stack now OWNS service access and policy types (Phase 3). Never apply it to an existing organization before
  # importing it and reading the plan: a value missing here is switched OFF in AWS.
  lifecycle {
    prevent_destroy = true
  }
}

module "ou" {
  source       = "../../modules/org/ou"
  root_id      = aws_organizations_organization.this.roots[0].id
  environments = var.environments
}

module "account" {
  source   = "../../modules/org/account"
  for_each = var.accounts

  name         = each.key
  email        = each.value.email
  environment  = each.value.environment
  env_to_ou_id = module.ou.env_to_ou_id
  owner        = each.value.owner
  cost_center  = each.value.cost_center
  pci_scope    = each.value.pci_scope
  tags         = each.value.tags
}
