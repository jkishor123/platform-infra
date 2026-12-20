# live/non-prod/sandbox/alerts

Security alerts for a **member account** (ADR 0010): the same `modules/monitoring/security-alerts` as the management and security accounts, in us-east-1 (IAM/sign-in events) and the two workload regions, every rule also forwarded to the central bus in the security account. EventBridge sees only its own account, so each account needs its own rules: root use and root sessions, `OrganizationAccountAccessRole` and break-glass use, IAM credential creation, tampering with these rules. This stack is the pattern for the other member accounts (copy it, set `ci.json`, add the account to `alert_member_accounts` in `live/_org`).

- The forwarding role lives under `/workload/` and carries `tf-apply-boundary`, because the member pipeline role may only create such roles (`modules/iam/github-oidc`); the central bus accepts that path.
- `enable_us_east_1 = false` skips the us-east-1 instance for an account whose `tf-apply` role is not yet in the region SCP's exempt list (`live/_org`, `alert_member_accounts`).
- Manual apply (`ci.json`). Apply order: `live/shared/security/alerts` (creates the bus), put its ARN in `network/shared-outputs.json`, then this stack. Confirm the SNS subscription mails (one per region).
- `ci.json` holds the placeholder account id (000000000000): replace it when the account exists.

Verified: mocked `terraform test` (4 runs), `terraform validate`, the module's tests and mutation checks, a Moto harness (`local/run-alerts.sh`, member section). **Not proven:** that the `/workload/` role and the boundary are enough for the real `tf-apply` role to create the stack (its profile for EventBridge/SNS/KMS/SQS in member accounts is unverified), that the bus policy accepts events from a role in a path, event patterns against real CloudTrail events, delivery.
