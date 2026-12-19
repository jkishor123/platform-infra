# Alarms with no action are silent: the evidence store would stop replicating and nobody would be told.
check "replication_alarms_have_a_destination" {
  assert {
    condition     = length(var.alarm_actions) > 0
    error_message = "alarm_actions is empty: replication alarms will fire silently. Set it to the security-alerts SNS topic (Phase 3d) before relying on them."
  }
}
