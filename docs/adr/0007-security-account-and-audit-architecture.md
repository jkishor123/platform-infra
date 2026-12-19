# ADR 0007: Security account and audit architecture

- Status: accepted (2026-12-19)

## Options considered
| Option | Security | Governance | Resiliency | Scalability | Cost | Reversibility |
|---|---|---|---|---|---|---|
| A. One of the existing shared accounts does everything (log-archive or tooling) | One compromised role can read, change and erase evidence | Weak separation of duties | OK | OK | Lowest | Medium |
| B. New `shared-security` (delegated admin) + `shared-log-archive` (write-once storage) + tooling (CI/state) | Separation of duties; archive nearly read-only | Clear ownership, matches PCI expectations | Good | New accounts covered automatically | One more account + per-account service fees | Medium (accounts are near-irreversible but tiny to add) |
| C. Per-account trails/Config, no org services | Gaps when an account is missed | Hard to prove completeness | Poor | Poor | Similar | High |

## Decision
**B.** `shared-security` is delegated administrator for GuardDuty, Security Hub, Config (aggregator), Access Analyzer and CloudTrail.
The management account keeps only Organizations rights. Organization CloudTrail (management events; S3 data events for the state buckets)
writes to a log-archive bucket with Object Lock (governance) and KMS; per-account Config and flow logs deliver to the same archive.
Retention: 13 months, first 3 immediately available (confirm with the QSA's reading of PCI DSS audit-log retention).

## Consequences
Per-account fees (Config recording, GuardDuty, Security Hub) grow with accounts: non-prod Config records daily, prod continuously.
Emulator support is uneven (docs/spike/SUMMARY.md): Moto covers org trail/Config/GuardDuty; Access Analyzer and Security Hub org-admin are mock-tested only.

## Revisit when
Auditors require a separate account for incident response tooling, or a multi-region/multi-org logging requirement appears.
