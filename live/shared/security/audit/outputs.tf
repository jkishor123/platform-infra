output "trail_arn" {
  value = module.trail.trail_arn
}

output "guardduty_detectors" {
  value = {
    "eu-central-1" = module.detection_eu_central_1.guardduty_detector_id
    "eu-west-3"    = module.detection_eu_west_3.guardduty_detector_id
  }
}
