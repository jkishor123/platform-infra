# ADR 0010: Detective alerts and cost controls

- Status: accepted (Phase 3d; defaults approved with "go with defaults")

## Context
Preventive controls (SCPs, ADR 0006) are staged and unproven on real AWS, and a break-glass path exists (ADR 0008). Something must tell a human when a guardrail is bypassed or removed, when break-glass is used, and when spend leaves its envelope.

## Options: detection
| Option | Security | Governance | Resiliency | Scalability | Cost | Operability | Reversibility |
|---|---|---|---|---|---|---|---|
| A. EventBridge rules per account on CloudTrail events -> encrypted SNS (email), plus a central bus in the security account | Alerts in seconds, our patterns, per-account blast radius | Rules are code, reviewed | Regional service, no agent | One module, instantiated per account/region | Pennies | Email now, chat/pager later by swapping the subscriber | High |
| B. Security Hub / GuardDuty findings only | Strong for threats, blind to "someone used break-glass" or "SCP changed" | Managed | High | High | Per-finding | Low | High |
| C. CloudTrail -> CloudWatch Logs metric filters + alarms | Works, but needs a log group per account and a filter per case | OK | OK | Clunky | Log ingestion cost | Medium | High |
| D. Do nothing until a SIEM exists | None | Fails the audit-trail expectation | n/a | n/a | 0 | n/a | n/a |

**Chosen: A**, alongside the GuardDuty/Security Hub from 3a (they cover threats; A covers our own control plane). Alert set: root sign-in or API use, any call through the BreakGlass role, pipeline apply role used outside GitHub OIDC (write calls without web-identity data), IAM user/login-profile/access-key creation, OIDC/SAML provider changes, Organizations SCP/OU/membership changes, CloudTrail/Config/GuardDuty switched off or reconfigured.
Regions: CloudTrail delivers IAM, Organizations and console sign-in events to **us-east-1 only**, so those rules live there; account-wide rules and audit-tampering rules live in every allowed region (eu-central-1, eu-west-3).
Topic encryption uses a CMK (EventBridge cannot publish to a topic using the AWS-managed SNS key).
Change your mind if: a SIEM or pager is introduced (swap the targets), or the alert volume from the pipeline rule is noisy (tighten its pattern).

## Options: cost
| Option | Notes |
|---|---|
| A. AWS Budgets per account (80% / 100% actual, 100% forecast) + one org-level anomaly monitor by service + cost-allocation tags + a REPORT-ONLY tag policy | Native, free for the first budgets, no agent. **Chosen.** |
| B. Third-party FinOps tool | Better dashboards, more access to grant, a cost of its own. Revisit when spend justifies it |
| C. Budgets only | Misses sudden spikes inside a budget |
Tag policy is report-only on purpose: enforcing tags through SCP request-tag conditions breaks many services; Terraform `default_tags` and CI checks enforce on our side.

## Consequences and honest limits
- **Proven here:** mocked `terraform test` (rule sets per scope, event names, the readOnly/web-identity guards mutation-checked, budget filter/threshold mutation-checked); Moto run `local/run-alerts.sh` (17 checks: rules, targets, CMK, topic policy, central bus policy, subscription) and the Moto org run with the tag policy.
- **Not proven:** that the patterns match REAL CloudTrail events (Moto's `test-event-pattern` is not implemented, so matching was not checked at all), alert delivery, SNS email confirmation, cross-account forwarding, budgets and the anomaly monitor (Moto: budgets `ListTagsForResource` missing -> provider hangs; Cost Explorer APIs 500), cost-allocation tag activation (AWS rejects keys it has not seen yet).
- **Gap:** the security-alerts module must also be instantiated in the **management account and every member account** with `central_event_bus_arn` pointing at the central bus. Only the shared-security account has a stack today, so events elsewhere do not alert yet. Add per-account instantiation to the account baseline.
- **Order matters:** do not populate the `break-glass` group (ADR 0008) until the alerts exist in the accounts break-glass can reach, `alert_emails` is set, and a real test event has been seen.
- A real incident found while building this: a test that mocked only the default provider used real credentials through the aliased providers. All aliases are now mocked, and the test file says so.
- Cost: topics, rules and budgets are near zero. Not free: only the first two action-enabled budgets are; plain budgets are about USD 0.02/day each, so eight budgets are roughly USD 3-4/month. No data is stored beyond CloudTrail's.

## Corrections after independent review (2026-12-19)
Fixed: (1) the "pipeline role outside CI" rule matched `webIdFederationData` exists=false on an intermediate object, which EventBridge treats differently from a leaf, so it would likely have fired on every legitimate OIDC apply; it now matches the leaf `federatedProvider`. Still unproven against a real event: record one real `tf-apply` event and run `aws events test-event-pattern` before relying on it. (2) The pipeline role in the management account had no budgets/Cost Explorer permissions, so the first CI apply of `live/_org` would have failed: a scoped `FinOps` statement was added. (3) The region SCP would have blocked this stack's us-east-1 events/SNS/KMS once promoted: `region_exempt_principal_arns` (default empty, exact role ARNs only) now exempts the security account's `tf-apply` role. (4) Replication alarms in other accounts could not publish to this topic: new `alarm_source_account_ids` adds a scoped CloudWatch statement on the topic and key. Wiring: set the stack's `alarm_source_account_ids` to the tooling and log-archive account ids, then set `alarm_actions` of `live/shared/tooling/state` and `live/shared/log-archive/archive` to the matching REGIONAL topic ARN (`topic_arns` output; the topic must be in the alarm's region). (5) The key grant uses `kms:EncryptionContext:aws:sns:topicArn` instead of `aws:SourceAccount` (the documented SNS pattern).
**Still open (not built):**
- **Management account is the largest gap.** Organizations API calls (SCP/OU changes), management root use and `OrganizationAccountAccessRole` use are recorded in the management account; EventBridge sees only its own account, so the `org_policy_or_ou_changed` rule deployed in the security account does essentially nothing until the module is instantiated in the management account. Do not populate `break-glass` before that.
- Missing detections: `OrganizationAccountAccessRole` use (it is SCP-exempt); root sessions via `AssumeRoot` (may appear as an assumed role with a Root issuer); Identity Center membership/IdP changes (adding a user to `break-glass`); tampering with the alert rules/topic/key themselves; `DeleteConfigurationAggregator`, GuardDuty filters, `DisableSecurityHub`, log-bucket policy changes; audit tampering in us-east-1.
- The member forwarding role has no path or permissions boundary, so CI cannot create it in member accounts as-is. The central bus accepts `PutEvents` from any org principal (spoofing/flooding of the topic): restrict to the forward-role name pattern. EventBridge targets have no dead-letter queue, so a KMS/SNS misconfiguration drops alerts silently. Email subscriptions need confirming (three topics = three mails, pending ones expire after 3 days): require a received test message before relying on them.
- Budgets: FORECASTED alerts can be rejected on brand-new accounts; no org-total or management-account budget; placeholder amounts. `finops_is_fully_on` warns permanently while `cost_allocation_tag_keys` is empty.
- Structural guard added: `scripts/check_test_mocks.py` (in `make check`) fails if a tested configuration has a provider alias that its test file does not mock; mutation-checked against the exact historical mistake.

## Update (checkpoint 5, 2026-12-20; see ADR 0017)
Built since: the four missing detections (Identity Center changes, root sessions, tampering with the alert rules/topic/key, `OrganizationAccountAccessRole` use), a member-account alerts stack (`live/non-prod/sandbox/alerts`; the forwarder role now has a configurable path and permissions boundary), central-bus restriction to the forwarder role name, and dead-letter queues. Still open: alerts in the other member accounts, DLQ alarms, the remaining tampering classes in `docs/EXCEPTIONS.md` section 6, and proof of any pattern on a real event.
