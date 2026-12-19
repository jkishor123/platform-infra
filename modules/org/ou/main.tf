locals {
  ou_names = toset(values(var.environments))
}

resource "aws_organizations_organizational_unit" "this" {
  for_each  = local.ou_names
  name      = each.key
  parent_id = var.root_id
  tags      = merge(var.tags, { "managed-by" = "terraform" })

  lifecycle {
    prevent_destroy = true
  }
}
