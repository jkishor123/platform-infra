# ADR 0011: Hardening the pipeline's foundations (state, audit archive, GitHub settings)

- Status: accepted (Phase 3e)
- Date: 2026-12-19

## Context
Everything the pipeline trusts sits in three places: the Terraform state buckets, the audit archive, and the GitHub repository that decides what reaches AWS.
Phase 2 and 3a left known gaps: no write-once protection on state, no server access logs, no alarm if replication silently stops (and two checkov skips that said so),
no replication of the audit evidence to the backup region, and repository settings that lived only in someone's clicks. PCI DSS 10.3 (protect logs from modification),
10.5 (retain, 3 months immediately available) and 6.5 (change control) make these more than hygiene.

## Options considered

### A. Object Lock on state buckets
| Option | Security | Governance | Resiliency | Scalability | Cost | Dev friction | Reversibility |
|---|---|---|---|---|---|---|---|
| A1. Governance mode, 30 d, below the 90 d version expiry | Old versions cannot be deleted or overwritten by normal principals | Bypass is an explicit, auditable permission | Recovers from a bad or malicious state write | none | tiny | none for normal runs (new versions are still written) | Cannot be turned off once on |
| A2. Compliance mode | Strongest: nobody can shorten it | Same | Same | none | tiny | A mistake (wrong retention) cannot be undone by anyone | None |
| A3. Do nothing (versioning only) | Anyone with `s3:DeleteObjectVersion` erases history | | | | | | |

**Chosen A1.** Compliance mode on state is not worth the irreversibility: state is operational data, not evidence, and a human sometimes has to remove a leaked secret from an old version. The lock is deliberately shorter than the version-expiry lifecycle so versions still age out (validated in the module).

### B. Replicating the audit archive to eu-west-3
| Option | Security | Governance | Resiliency | Scalability | Cost | Dev friction | Reversibility |
|---|---|---|---|---|---|---|---|
| B1. Same-account cross-region replication, Replication Time Control (15 min) + metrics + two alarms, replica is its own Object-Lock (governance) bucket with its own KMS key | A deleted or encrypted primary does not take the evidence with it; delete markers are not replicated | Replica carries the same retention and bypass rules | Survives loss of a region and a destructive mistake | Fine | Storage x2, RTC ~USD 0.015/GB, one more key | none | Can be switched off; the replica stays |
| B2. AWS Backup vaults with vault lock | Strong, separate control plane | Another system to govern | Good | Good | Higher (backup pricing) | New tooling | Medium |
| B3. Cross-ACCOUNT replica in a separate backup account | Strongest (an attacker in log-archive cannot touch it) | Best | Best | Fine | Account + roles | More cross-account IAM | Medium |
| B4. Nothing (primary only) | | | | | | | |

**Chosen B1.** It closes the gap with the least new machinery. B3 is the stronger answer for a real assessment and is the revisit trigger below: a compromise of the log-archive account itself could still reach both regions.

### C. GitHub settings
| Option | Security | Governance | Resiliency | Scalability | Cost | Dev friction | Reversibility |
|---|---|---|---|---|---|---|---|
| C1. `github` Terraform provider, manual apply, credentials from the environment (GitHub App preferred) | Controls are reviewed, versioned, reviewed and versioned, but NOT drift-monitored (CI skips this stack: it needs GitHub credentials, not an AWS role); a UI change to the ruleset is not noticed until the next manual plan | A change to the gate needs a reviewed PR | n/a | One module for many repos | free | Needs a GitHub App/token for the admin who applies | High |
| C2. Console settings plus a written checklist | Drifts silently | Not auditable | | | | Lowest | |
| C3. Organization-wide rulesets only | Good | Good | | Best for many repos | needs org admin | Less repo-specific (environments still separate) | |

**Chosen C1.** The apply stays manual: this stack edits the controls the pipeline depends on, so it must not be applied by the pipeline itself.

## Decision
- **State buckets** (`modules/state/backend`): Object Lock at creation, Governance 30 d on both the primary and the replica bucket; S3 server access logs to a log bucket per region; EventBridge notifications on; Replication Time Control and metrics on the replication rule; alarms on `OperationsFailedReplication` (any) and `ReplicationLatency` (> 15 min). The two Phase 2 checkov skips are gone.
- **Audit archive** (`modules/audit/log-archive`): replica bucket in eu-west-3 (Object Lock Governance, same retention, SSE-KMS with its own rotating key that has the same destruction deny), replication role scoped to this bucket and account, same RTC, metrics and alarms, access logs in both regions. Three deferred checkov skips are gone.
- **GitHub** (`modules/github/repo-settings`, `live/shared/github`): private repository, squash-only merges, ruleset on the default branch with no bypass actors (CODEOWNERS review, last-push approval, signed commits, linear history, required `checks`), Actions restricted to GitHub-owned plus three listed actions, read-only default token, and the Environments `org`, `tooling`, `nonprod`, `prod` with deployment limited to `main` and required reviewers (no self-review) on org, tooling and prod.
- Alarms take an optional `alarm_actions` (SNS) list. They exist now; they notify nobody until the Phase 3d topic is wired in.

## Consequences
- **Existing buckets need a migration, not an in-place change.** `object_lock_enabled` is set when the bucket is created. No state or archive bucket exists in real AWS yet (everything so far ran on emulators), so this is greenfield. If a bucket had already been created without it, Terraform would want to replace it, and `prevent_destroy` stops that on purpose; the safe path is a new bucket plus copying the state objects (the Phase 2 migration drill is the model). Whether AWS lets you enable Object Lock on an existing, replicated bucket was not verified here.
- Replication copies objects written **after** it is enabled. Existing archive objects would need S3 Batch Replication (not built).
- Bucket names are capped (state 56, archive 50 characters) so the `-logs`, `-replica` and `-rlogs` names stay valid.
- Access-log buckets use SSE-S3 and carry no Object Lock: S3 log delivery rejects KMS and Object Lock targets. Four justified checkov skips per log bucket replace the two removed ones; the logs are not evidence of record (CloudTrail is).
- Governance lock means a leaked secret in an old state version needs a break-glass bypass to remove.
- Signed commits and CODEOWNERS review are enforced by the ruleset: contributors need signing set up before the first PR.
- The GitHub stack has no AWS account behind it. `ci.json` carries a placeholder only because the stack detector requires the field (see the report to the platform owner: CI must skip planning it).

## What was proven, and what was not
| Claim | Evidence |
|---|---|
| Lock mode/days, logging targets, notifications, RTC/metrics, alarm wiring, role scope, delete markers off | Mocked `terraform test` (mutation-checked) and read back through the AWS API on LocalStack (82 checks) |
| The replica lives in eu-west-3 with its own key and lock | LocalStack read-back |
| GitHub ruleset, environments, Actions permissions | **Mock provider only. Nothing ran against GitHub.** The first real plan is the real test. |
| Object Lock enforcement, log delivery, that replication actually runs and the alarms fire, RTC behaviour, bucket and key policy evaluation | **Not proven.** LocalStack does not replicate and does not enforce these |
| Environment reviewers and secret scanning on a private repository | Depend on the GitHub plan (Team/Enterprise, Advanced Security); unverified |

## Revisit when
- A PCI assessor or the threat model asks for evidence that survives compromise of the log-archive account: move the replica to a separate backup account (B3).
- Replication or RTC cost becomes visible in the bill (large archive volume).
- A second repository appears: move the common rules to organization rulesets (C3).
- Object Lock on state gets in the way of a legitimate operation more than twice: reconsider the retention or the bypass principals.

## Corrections after independent review (2026-12-19)
- **"Write-once" is "tamper-resistant", not tamper-proof.** The archive uses GOVERNANCE lock; the pipeline role may maintain the bucket and key policies, so a compromised apply could weaken the denies. Added: `guardrails-core` denies `s3:BypassGovernanceRetention` to everyone except break-glass (not even the pipeline). Still open: COMPLIANCE mode for the archive, or moving policy changes behind break-glass only; the separate backup account (option B3) remains the stronger answer.
- **Alarms default to silent** (`alarm_actions = []`), and a replication rule that never starts produces no metric data, which `notBreaching` treats as OK. A `check` now warns when no destination is set. Not built: a pending-replication alarm and an EventBridge rule on replication failure.
- **Verification count.** The LocalStack run stopped before its last two lines (blocked-destroy and final PASS), so it is NOT a clean pass; it was re-run to completion afterwards: 83 PASS lines, including "archive destroy is blocked BY prevent_destroy" (the check now asserts the prevent_destroy error text) and the final line. Mocked test counts and LocalStack counts are separate: they are not one number.
- Replica bucket policy now has the same policy-tamper deny as the primary. The required status check is bound to GitHub Actions (`integration_id` 15368). `tooling` environment reviewers are validated like org and prod; note a GitHub environment accepts ONE approver from the list, so ADR-0004's "two reviewers" is not enforced. `ci=skip` is limited to `live/shared/github` and refuses stacks that use the AWS provider; `ci.json` files are CODEOWNED.
- Unverified: Object Lock with the S3 backend on real S3 (LocalStack does not enforce retention), whether AWS allows enabling Object Lock on an existing bucket (the migration advice may be unnecessary), SSE-S3 objects are skipped by KMS-only replication without an alarm (state bucket denies non-KMS writes; the archive has no such deny), GitHub merge deadlock risk with `require_code_owner_review` while CODEOWNERS still has placeholder teams (recovery: a repo admin sets the ruleset to `evaluate`).
