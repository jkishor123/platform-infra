check "someone_receives_the_alerts" {
  assert {
    condition     = length(var.alert_emails) > 0
    error_message = "alert_emails is empty: alerts are published to SNS but nobody is subscribed. Add a monitored mailbox before relying on detection (and before populating the break-glass group)."
  }
}

check "central_bus_is_not_a_placeholder" {
  assert {
    condition     = !can(regex(":000000000000:", local.bus))
    error_message = "central_event_bus_arn is still the placeholder: forwarding to security will not work. Apply live/shared/security/alerts, then set the real ARN in network/shared-outputs.json."
  }
}
