locals {
  shared   = jsondecode(file("${path.module}/../../../../network/shared-outputs.json"))
  registry = jsondecode(file("${path.module}/../../../../network/cidr-registry.json")).vpcs

  # name -> attachment id, from the variable or the committed outputs (empty until the spokes have attached)
  attachment_ids = var.attachments != null ? var.attachments : try(local.shared.tgw_attachments, {})

  # The environment of every attachment comes from the CIDR registry (single source of truth), never from a free-text input.
  attachments = { for name, id in local.attachment_ids : name => { attachment_id = id, environment = local.registry[name].env } }
}

resource "terraform_data" "attachments_are_registered" {
  lifecycle {
    precondition {
      condition     = alltrue([for name, id in local.attachment_ids : contains(keys(local.registry), name)])
      error_message = "an attachment is named after a VPC that is not in network/cidr-registry.json: its environment (and so its route table) is unknown."
    }
  }
}

module "tgw" {
  source                = "../../../../modules/network/tgw"
  share_with_principals = var.share_with_principals != null ? var.share_with_principals : [local.shared.organization_arn]
  flow_log_bucket_arn   = coalesce(var.flow_log_bucket_arn, local.shared.flow_log_bucket_arn)
  ram_share_enabled     = var.ram_share_enabled
  attachments           = local.attachments

  depends_on = [terraform_data.attachments_are_registered]
}
