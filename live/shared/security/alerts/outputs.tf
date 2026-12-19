output "central_event_bus_arn" {
  description = "Give this to member-account instances of modules/monitoring/security-alerts as central_event_bus_arn."
  value       = module.central_bus.bus_arn
}

output "topic_arns" {
  value = {
    us-east-1    = module.alerts_global.topic_arn
    eu-central-1 = module.alerts_eu_central_1.topic_arn
    eu-west-3    = module.alerts_eu_west_3.topic_arn
  }
}
