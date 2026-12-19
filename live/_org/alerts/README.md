# live/_org/alerts

Security alerts for the **management account** (ADR 0010): SCP/OU changes, root use, `OrganizationAccountAccessRole` and break-glass use are recorded here, so this account needs its own rules, forwarded to the central bus in the security account.
Manual apply: the org pipeline role only manages Organizations (+FinOps), not SNS/KMS/EventBridge/IAM. Apply order: `live/shared/security/alerts` first (creates the bus), put its ARN in `network/shared-outputs.json`, then this stack. Confirm the SNS email subscriptions (3 regions = 3 mails).
Do not populate the `break-glass` group before both alert stacks are applied and a real test event arrived.
Unproven: event patterns against real CloudTrail events; delivery; cross-region forwarding to the bus.
