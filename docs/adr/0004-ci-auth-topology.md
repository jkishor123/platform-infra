# ADR 0004: How CI authenticates to AWS accounts

- Status: accepted (2026-12-19)

## Options considered
| Option | Security | Governance | Resiliency | Scalability | Dev friction | Reversibility |
|---|---|---|---|---|---|---|
| A. OIDC provider + `tf-plan`/`tf-apply` roles in **every** account | Exact `sub` per account/env; no admin role used | Trust policy in each account is auditable IaC | No central dependency | Linear; bootstrap per account | Low | High |
| B. Hub role in tooling account, role-chain to spokes | Central choke point, easier to audit | Single place | Hub outage blocks all deploys; 1h chaining cap | Good | Low | Medium |
| C. CI assumes `OrganizationAccountAccessRole` | Admin everywhere from one token | Weak | OK | Easy | Lowest | High |

## Decision
**A.** Environment name in the OIDC `sub` maps 1:1 to the account's trust policy; no SPOF; no chaining. C rejected outright.

## Consequences
Every account needs a one-time bootstrap of the OIDC module (human, time-boxed, logged; automate at ~15 accounts/month-scale onboarding via StackSets or a bootstrap pipeline). Management account gets a narrow `tf-apply-org` role (Organizations actions only, no CloseAccount/LeaveOrganization/DeleteOrganization).

## Hardening decisions added after the Phase 2 review (2026-12-19)
- **Permissions boundary binds created roles.** `tf-apply-boundary` itself denies creating roles without the boundary, removing it, IAM users/access keys, and changing roles outside the path `/workload/` (so `OrganizationAccountAccessRole`, SSO roles and the CI roles are untouchable). Convention that follows: **every IaC-created IAM role must use `path = "/workload/"` and the boundary**.
- **Separate `tooling` environment** (two reviewers) for the account holding all state. Its boundary denies changing state buckets/keys and reading other zones' state; stacks that manage state or CI roles are `"apply": "manual"` (planned by CI, applied by a human) so a pipeline can never edit its own identity or the state it depends on.
- **Plan role cannot read customer data** (`ReadOnlyAccess` + deny on S3 object reads except its own state prefix, DynamoDB/SQS/Kinesis data reads, secrets). A PR can edit its own workflow, so this is what limits a malicious branch. Cost: plans of stacks that read S3 objects or secrets via data sources will fail until given an explicit exception.

## Accepted risks (not fixed in code)
- The `apply` OIDC `sub` carries the environment but not the branch/workflow; branch restriction and reviewers live in GitHub Environment settings (checklist, Phase 3 codifies). Evaluate GitHub's customizable `sub` claim and AWS support for extra claim keys (`job_workflow_ref`) once a real account exists.
- Any identity that can create IAM OIDC/SAML providers could create a persistent bounded backdoor; detective control (CloudTrail alert) lands in Phase 3.
- No Object Lock/MFA-delete on state buckets and no replication-failure alarm yet (Phase 3).
- Per-stack approvals scale linearly (N stacks = N approvals); batch approvals when stack count grows.

## Revisit when
More than ~50 accounts or auditors require one central deployment identity: move to B.
