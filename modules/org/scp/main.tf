locals {
  attachments = merge([
    for name, p in var.policies : { for label, id in p.targets : "${name}:${label}" => { policy = name, target = id } }
  ]...)
}

resource "aws_organizations_policy" "this" {
  for_each    = var.policies
  name        = each.key
  description = each.value.description
  type        = "SERVICE_CONTROL_POLICY"
  content     = each.value.content
  tags        = merge(var.tags, { "managed-by" = "terraform" })
}

resource "aws_organizations_policy_attachment" "this" {
  for_each  = local.attachments
  policy_id = aws_organizations_policy.this[each.value.policy].id
  target_id = each.value.target
}
