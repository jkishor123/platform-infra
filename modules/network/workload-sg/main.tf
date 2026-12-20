# Workload security group baseline (CDE controls: PCI DSS 1.2/1.3 restrict traffic to what is necessary, deny all else).
# Default posture: no inbound, no outbound. Rules are explicit, one resource per source/destination, each with a description.
locals {
  tags = merge(var.tags, {
    owner         = var.owner
    "cost-center" = var.cost_center
    env           = var.environment
    "pci-scope"   = tostring(var.pci_scope)
    "managed-by"  = "terraform"
  })

  rfc1918 = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]

  # One flat map per direction; keys use the rule name and the position, never an ID, so they are known at plan time.
  ingress = merge([for k, r in var.ingress_rules : merge(
    { for i, c in r.cidrs : "${k}/cidr/${i}" => merge(r, { cidr = c, sg = null, pl = null }) },
    { for i, s in r.security_group_ids : "${k}/sg/${i}" => merge(r, { cidr = null, sg = s, pl = null }) },
    { for i, p in r.prefix_list_ids : "${k}/pl/${i}" => merge(r, { cidr = null, sg = null, pl = p }) },
  )]...)
  egress = merge([for k, r in var.egress_rules : merge(
    { for i, c in r.cidrs : "${k}/cidr/${i}" => merge(r, { cidr = c, sg = null, pl = null }) },
    { for i, s in r.security_group_ids : "${k}/sg/${i}" => merge(r, { cidr = null, sg = s, pl = null }) },
    { for i, p in r.prefix_list_ids : "${k}/pl/${i}" => merge(r, { cidr = null, sg = null, pl = p }) },
  )]...)
}

resource "aws_security_group" "this" {
  #checkov:skip=CKV2_AWS_5:This module IS the reusable group; the workload that attaches it lives in the calling stack, outside the scan unit.
  name_prefix            = "${var.name}-"
  description            = var.description
  vpc_id                 = var.vpc_id
  revoke_rules_on_delete = false
  tags                   = merge(local.tags, { Name = var.name })

  # PCI scope: nothing from a public range may reach the CDE directly.
  lifecycle {
    create_before_destroy = true
    precondition {
      condition     = !var.pci_scope || alltrue(flatten([for r in values(var.ingress_rules) : [for c in r.cidrs : anytrue([for p in local.rfc1918 : tonumber(split("/", c)[1]) >= tonumber(split("/", p)[1]) && cidrhost("${split("/", c)[0]}/${split("/", p)[1]}", 0) == cidrhost(p, 0)])]]))
      error_message = "pci_scope = true: every ingress CIDR must lie inside RFC 1918 private space (10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16)."
    }
  }
}

resource "aws_vpc_security_group_ingress_rule" "this" {
  for_each                     = local.ingress
  security_group_id            = aws_security_group.this.id
  description                  = each.value.description
  ip_protocol                  = each.value.protocol
  from_port                    = each.value.from_port
  to_port                      = each.value.to_port
  cidr_ipv4                    = each.value.cidr
  referenced_security_group_id = each.value.sg
  prefix_list_id               = each.value.pl
  tags                         = local.tags
}

resource "aws_vpc_security_group_egress_rule" "this" {
  for_each                     = local.egress
  security_group_id            = aws_security_group.this.id
  description                  = each.value.description
  ip_protocol                  = each.value.protocol
  from_port                    = each.value.from_port
  to_port                      = each.value.to_port
  cidr_ipv4                    = each.value.cidr
  referenced_security_group_id = each.value.sg
  prefix_list_id               = each.value.pl
  tags                         = local.tags
}
