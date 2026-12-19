locals {
  registry = jsondecode(file("${path.module}/../../../../network/cidr-registry.json"))
  shared   = jsondecode(file("${path.module}/../../../../network/shared-outputs.json"))
  vpc      = local.registry.vpcs["prod-core"]
}

module "vpc" {
  source = "../../../../modules/network/vpc"

  name                = "prod-core"
  cidr_block          = local.vpc.cidr
  az_names            = var.az_names
  transit_gateway_id  = coalesce(var.transit_gateway_id, local.shared.transit_gateway_id)
  flow_log_bucket_arn = coalesce(var.flow_log_bucket_arn, local.shared.flow_log_bucket_arn)
  interface_endpoints = var.interface_endpoints
  tags                = { env = "prod", "pci-scope" = "true" }
}
