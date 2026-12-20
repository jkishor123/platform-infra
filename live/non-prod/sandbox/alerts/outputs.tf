output "topic_arns" {
  value = merge(
    var.enable_us_east_1 ? { us-east-1 = module.alerts_global[0].topic_arn } : {},
    { eu-central-1 = module.alerts_eu_central_1.topic_arn, eu-west-3 = module.alerts_eu_west_3.topic_arn },
  )
}
