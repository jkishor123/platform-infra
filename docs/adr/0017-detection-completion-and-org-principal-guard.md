# ADR 0017: Completing the detections, restricting the central bus, and guarding organization principals

- Status: accepted (checkpoint 5 of `docs/ROADMAP.md`, autonomous run)
- Date: 2026-12-20

## Context
ADR 0010 listed what it did not build: detections for Identity Center membership changes, root sessions, tampering with the alert rules and `OrganizationAccountAccessRole` use; alerts in member accounts; a central bus that accepts events from any organization principal; targets without dead-letter queues. ADR 0007 made `aws_organizations_organization` the owner of service access principals and policy types, so a value dropped from a list is switched OFF in AWS on the next apply, and nothing in CI noticed. Nothing here can be tested on real AWS (owner decision), so every choice must be checkable on mocks and emulators and say what it cannot show.

## Decision 1: how to stop a service principal being removed silently
| Option | Security | Governance | Resiliency | Scalability | Cost | Dev friction | Reversibility |
|---|---|---|---|---|---|---|---|
| A. Python script in `make check` comparing the Terraform defaults with a committed allowlist | Catches the one-line removal and the bypasses we thought of | Allowlist change is CODEOWNERS-reviewed (`/scripts/`) | Static, no AWS | One file per list | Zero | One extra file to edit on a deliberate removal | High |
| B. Terraform `precondition` / `check` inside `live/_org` | In the config itself, but the same PR can delete the check | Same PR edits both | Plan-time | Fine | Zero | Low | High |
| C. Policy-as-code on the plan JSON (OPA/conftest) | Sees the real diff, overrides included | Strong | Needs plan access in CI (AWS read) | Good | New tool, pinned, and the plan needs credentials | Medium | Medium |
| D. Do nothing; rely on the plan summary reviewers read | None for a one-line list change | Weak | - | - | 0 | None | - |

**Chosen: A**, plus the existing `checks.tf` warning as a second signal. B alone is deletable in the same change; C is better but needs AWS read access in CI, which is dormant and out of scope. The script reads defaults, not plans (stated in its docstring and `docs/EXCEPTIONS.md`). Change my mind when plan-time CI is enabled: then C replaces A.

## Decision 2: tamper detection on the alert pipeline
| Option | Security | Operability | Notes |
|---|---|---|---|
| A. One rule matching `events` rule/target changes by name prefix, our SNS topic and our KMS key | Catches silencing at every step | Alerts on our own applies (the same API calls) | Chosen |
| B. A, but exclude the pipeline role by `anything-but` wildcard | Quieter | A wrong exclusion hides an attacker using that role; unproven on real events | Rejected for now |
| C. An SCP denying `events:DisableRule`/`DeleteRule` | Prevents instead of detects | Needs a carve-out for the pipeline and break-glass | Not built; listed in `docs/EXCEPTIONS.md` section 6 |
Chosen: A (noise accepted as a change notification). Identity Center changes are `regional` scope because CloudTrail records them in the Identity Center home region; root sessions match the `AssumeRoot` call, the `AssumedRoot` identity type and a root session issuer; `OrganizationAccountAccessRole` matches the role by issuer ARN wherever the module runs (member accounts included).

## Decision 3: central bus and delivery failures
- **Bus policy:** keep the `aws:PrincipalOrgID` condition and add `ArnLike aws:PrincipalArn` on the forwarder role name under paths `/` and `/workload/` (the member pipeline may only create roles under its workload path and with its boundary, so the member forwarder role carries both). Alternative (one `Allow` statement per member account) does not scale and still trusts every role in that account. Unproven: that EventBridge presents the forwarder role as `aws:PrincipalArn` for cross-account `PutEvents`; if not, forwarding fails closed and the DLQ keeps the event.
- **Dead-letter queues** for every rule target and for the bus rule: SSE-SQS, 14 days, writable only by EventBridge from our own rules (`aws:SourceArn`), TLS-only. A DLQ alarm is **not** built: an alarm publishing to the same topic shares the failure it would report. A second channel is an open item.

## Consequences
Member accounts can have alerts with one copied stack (`live/non-prod/sandbox/alerts` is the pattern; the region SCP exemption list follows `alert_member_accounts`). Every new pattern is proven only as pattern text (mocked tests, mutation-checked) and as an applied rule (Moto); none is proven to match a real CloudTrail event. The guard cannot see overrides made outside the repository.

## Revisit when
A real event of each kind has been recorded (replace assumptions with fixtures); plan-time CI exists (move Decision 1 to plan policy); the alert noise from our own applies makes responders ignore the rule (adopt B after a real-event test or C).

## Review notes (tf-reviewer, checkpoint 5)
- The principal guard is a static hint, not a control: it reads Terraform text, not plans. After the review it strips comments, requires exactly one definition of each variable, refuses override files in `live/_org` and flags `TF_CLI_ARGS`/`-var-file`, but a real HCL parser or a plan check would still be stronger. The real control is CODEOWNERS on `/live/_org/`, `/scripts/` and `/.github/` (placeholder teams today).
- "Catches silencing at every step" is overstated: `alert_pipeline_tampered` also matches its own name prefix, so disabling that one rule is not reported by it.
- The member `tf-apply` exemption from the region SCP is wider than its purpose (all regions, all services in those accounts); narrowing it to `us-east-1` and the needed actions is open.
- The bus condition is a naming convention: a compromised member pipeline that may create `/workload/security-alerts-forward-*` roles could spoof alerts if the boundary allows `events:PutEvents` (not verified).
