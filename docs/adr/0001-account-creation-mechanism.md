# ADR 0001: How AWS accounts are created

- Status: accepted (user approved Phase 1 plan 2026-12-19)
- Date: 2026-12-19

## Context
Need repeatable, reviewable account creation placed in an OU by environment (2 OUs: prod, non-prod), via Terraform
modules, validated locally. ~6-12 accounts now, PCI scope in some prod accounts, platform team of 6.

## Options considered
| Option | Security | Governance | Resiliency | Scalability | Cost | Dev friction | Reversibility |
|---|---|---|---|---|---|---|---|
| A. Plain Terraform `aws_organizations_account` module | Good; we own every guardrail | Good: all in Git, CODEOWNERS | Few moving parts | Fine to ~30-50 accounts | None | PR-based, simple | High: can swap to B later, accounts are importable |
| B. Control Tower + Account Factory for Terraform (AFT) | Strong managed guardrails | Strong, opinionated landing zone | More AWS-managed parts (Step Functions, CodePipeline, DynamoDB) | Very good | Extra services + effort | Heavy to learn/debug | Low: landing zone is hard to leave |
| C. Control Tower Account Factory via console/Service Catalog | Good | Weak audit trail | OK | Poor | Low | Click-ops, violates "via Terraform" | Medium |

## Decision
**A.** It is the simplest option that meets every stated requirement, is fully testable locally (Moto), and keeps a clean
seam for adopting Control Tower guardrails later. We accept building our own baseline (CloudTrail/Config/SCPs) in Phase 3.

## Consequences
- Accounts cannot truly be deleted by Terraform: `close_on_deletion=false` and `prevent_destroy` are hard-coded.
- Member accounts get `OrganizationAccountAccessRole` (admin, trusts management account); replaced/locked down in baseline.
- Root-user hardening is a runbook item, not Terraform.

## Revisit when
Accounts > ~30, auditors require a managed landing zone, or baseline maintenance cost exceeds AFT's.
