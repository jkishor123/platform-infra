# ADR 0002: Plan/apply orchestration

- Status: accepted (user approved Phase 2 plan with defaults, 2026-12-19)

## Context
80 developers must change infrastructure via PRs without tickets; platform team of 6 is a gateway, not a bottleneck. PCI scope; no long-lived credentials.

## Options considered
| Option | Security | Governance | Resiliency | Scalability | Cost/ops | Dev friction | Reversibility |
|---|---|---|---|---|---|---|---|
| A. GitHub Actions + OIDC | No standing credentials; per-job tokens | Environments, CODEOWNERS, audit in GitHub | Hosted runners, no server of ours | Matrix per stack | Low; we write glue | PR comments, familiar | High (scripts hold the logic) |
| B. Atlantis | Long-lived server holding org-wide creds, webhook surface | Good PR workflow | We run/patch/HA it | OK | Ops burden on 6 people | Very good | Medium |
| C. HCP Terraform | Strong runs/policy | Strong | SaaS dependency | Very good | Per-resource pricing | Good | Medium; new external trust boundary for PCI |

## Decision
**A.** Smallest attack surface and no extra system to operate. Logic lives in `scripts/` (testable locally); workflows are thin.

## Consequences
We own PR plan comments, stack detection, drift reports and locking discipline. A PR can alter its own workflow, so the plan role is read-only and `.github/` is CODEOWNERS-protected; apply is bound to a protected environment.

## Revisit when
Drift/policy needs outgrow scripts (consider HCP/OPA), or runner security becomes a problem (self-hosted ephemeral runners in a VPC).
