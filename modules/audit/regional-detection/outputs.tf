output "guardduty_detector_id" {
  value = aws_guardduty_detector.this.id
}

output "region" {
  value = data.aws_region.this.region
}
