# live/shared/security/alerts

Detective alerts for the **shared-security** account (ADR 0010): EventBridge rules -> encrypted SNS topic, in us-east-1 (IAM / Organizations / sign-in events)
and in both allowed workload regions (audit-service tampering), plus the central alert bus members forward to. Manual apply.

Not covered here (gap): the SAME module must be instantiated in the management account and every member account
(`modules/monitoring/security-alerts` with `central_event_bus_arn` = this stack's output). Until that exists only events in the security account alert.
Alert delivery, rule matching on real CloudTrail events and SNS email confirmation are unproven (no emulator evidence).
Do not populate the `break-glass` group before `alert_emails` is set and a test event has been seen.
