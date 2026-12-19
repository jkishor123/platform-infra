# ADR 0006: SCP strategy and rollout

- Status: accepted (user approved Phase 3 plan with defaults, 2026-12-19)

## Context
Two OUs only. Guarantees needed for auditors/PCI (no root, no long-lived keys, audit services cannot be switched off, regions limited,
CI identity protected) **without** turning the platform team into a ticket queue. A wrong SCP can lock out CI and humans; SCPs never
affect the management account. Limits: 5 SCPs per target (FullAWSAccess counts), 5,120 bytes each.

## Options considered
| Option | Security | Governance | Resiliency (lock-out risk) | Scalability | Dev friction | Reversibility |
|---|---|---|---|---|---|---|
| A. Deny-list on top of FullAWSAccess, short high-value set | Strong for the listed risks; unknown services stay open | Clear, auditable | Medium: a bad deny can lock out, mitigated by staging + break-glass | Good | Low | High |
| B. Allow-list per OU/account | Strongest | Heavy upkeep | Worst: every new service is an outage until allowed | Poor | High (tickets) | Medium |
| C. Control Tower guardrails | Good | Good | Good | Good | Medium | Low (ADR-0001 rejected CT) |

## Decision
**A**, as five SCPs: `guardrails-core`, `region-restriction`, `security-floor` (root); `prod-hardening` (prod OU), `nonprod-cost` (non-prod OU);
`pci-cde` per PCI account. (Deviation from the plan table: IMDSv2 and public-ACL denials moved to `security-floor` at root so non-prod gets the same floor as prod.)
Root carries 3 custom SCPs (+FullAWSAccess = 4 <= 5).
**Staged rollout** per policy: `off | canary | nonprod | full`. `canary` = account-level attachment on `sandbox`; `nonprod` adds the non-prod OU; `full` = final target (root / prod OU / PCI accounts).
New policies start at `canary`. Exempt principals use `ArnNotLike aws:PrincipalArn` (break-glass SSO role, `OrganizationAccountAccessRole` until Phase 3c removes the bootstrap need);
`tf-apply` is exempt only where it must configure the thing (account protections), **never** from the CI-identity protection (a pipeline must not edit its own identity).
`pci-cde` denies internet gateways and public IPs by default: internet ingress for cardholder-data apps belongs in a separate DMZ account.

## Consequences
- Testing: lint (parliament) + decoded-JSON structure tests + `scp_sim` (our model of SCP evaluation) + a real verification script run later. Until run against a real org, SCPs are "modelled, not proven".
- To verify in a real sandbox: whether denying the root principal also blocks centralized-root-access (`sts:AssumeRoot`) sessions; the current list of global-service actions for the region SCP.
- Manual exception path for the CDE internet restriction needs an owner and a documented process.

## Revisit when
An allow-list becomes viable for the CDE account (stable service set), or accounts exceed what two OUs express (then a third OU, new ADR).
