check "someone_receives_the_alerts" {
  assert {
    condition     = length(var.alert_emails) > 0
    error_message = "alert_emails is empty: alerts are published to SNS but nobody is subscribed. Add a monitored mailbox before relying on detection (and before populating the break-glass group)."
  }
}
