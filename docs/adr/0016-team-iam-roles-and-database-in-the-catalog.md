# ADR 0016: Team IAM roles and databases in the catalog: what a team may call, and how IAM stays reviewed

- Status: accepted (owner decision: "then `iam-role`, `rds-postgres`" as catalog modules, roadmap 2026-12-20; membership and review design by the platform builder, checkpoint 2)
- Date: 2026-12-20

## Context
After `s3-bucket` and `sqs-queue`, the next high-volume tickets are "a role for my service" and "a database". ADR 0014 lets a team stack contain only `module` blocks that call modules in the `CATALOG` constant, and lets the owning team approve its own stack. Two questions follow: which new modules are safe for teams to call, and how a new IAM role is reviewed when a team-owned file would otherwise approve it. The case says teams create roles only through a module that forces a path prefix and the permissions boundary (`docs/CASE.md`); the pipeline's own boundary (`modules/iam/github-oidc`) lets `tf-apply` manage roles only below one path (`/workload/`) and only with `tf-apply-boundary`.

## Options considered
| Option | Security | Governance / PCI | Resiliency | Scalability | Cost | Operability / dev friction | Reversibility |
|---|---|---|---|---|---|---|---|
| A. `iam/service-role` and `database/rds-postgres` in the team catalog; IAM module blocks only in `iam.tf`, owned by platform and security; boundary ARN checked as a literal | A role cannot exist without the boundary (module refuses, checker requires the account's literal); a team cannot widen what the module's guards and the boundary cap | A new role is always a platform/security approval, a new database is not (it is secure by construction); evidence is two files and one checker rule | No new moving parts | 12 teams, many roles: the review is on the diff of one small file, not on the whole stack | None | One extra file name to learn; the first role waits for a reviewer | High: remove the entry from `CATALOG` |
| B. Platform creates every role on request (not in the catalog) | Strongest, nothing for a team to get wrong | Clear, but the case's 5-day ticket queue returns | The platform becomes the bottleneck for every service | Poor | Platform time | Highest friction | High |
| C. Teams write `aws_iam_role` with a boundary, a checker allows that one resource | Policy and trust JSON are free-form; the checker would have to understand them (a hand-rolled parser of IAM, the attack surface ADR 0014 refused for providers) | Weak evidence | Fine | Fine | None | Low | Medium |
| D. Do less: no team IAM, no team database in the catalog | Safe | Nothing to audit | Nothing built | None | None | Teams go around the platform | High |
| E. Put `eks/cluster` in the catalog too | A team could create a cluster, a new blast radius and cost | Cluster ownership and PCI scoping are platform decisions | Many clusters | Poor | Each cluster costs a control-plane fee (about 73 USD/month, an unverified estimate) before any node | Easy for the team | Medium |

## Decision
**A**, with `eks/cluster` kept out (ADR 0015, a test asserts it).
- `database/rds-postgres`: in the catalog. It is private, encrypted, backed up, deletion-protected and TLS-only by construction, creates no IAM, and its inputs cannot make it public. A team still chooses sizes, so cost is review-by-team.
- `iam/service-role`: in the catalog under three extra rules enforced by `scripts/check_team_stacks.py` (each has a failing test):
  1. The module block must sit in **`iam.tf`**, and `iam.tf` may contain only IAM catalog modules. CODEOWNERS gives `**/iam.tf` to platform and security only (the rule sits after the team rules, last match wins; the script evaluates it). A team approves `main.tf`, never a new role.
  2. `permissions_boundary_arn` must be a **string literal equal to `arn:aws:iam::<account id from ci.json>:policy/tf-apply-boundary`**. The module itself also refuses a null, empty, malformed or other-account boundary (variable validation plus a resource precondition).
  3. `path_root` may not be set by a team.

### Role path: `/workload/teams/<team>/`, not `/teams/<team>/`
The case text says `/teams/<team>/`. The pipeline's boundary denies role creation and changes for any role outside **one** configured path (`workload_role_path`, default `/workload/`, validated as a single segment), so a role at `/teams/<team>/` could not be created by `tf-apply` at all. Options: (1) change the pipeline's path to `/teams/` (touches the live `ci-roles` stacks and ADR 0004's convention); (2) put team roles below the existing path. **Chosen: (2)**, `<path_root>teams/<team>/` with `path_root` defaulting to `/workload/`: nothing existing changes, the team segment is still in the path (a policy or SCP can match `/workload/teams/payments/*`), and `docs/CASE.md` is corrected to say so. Revisit if the pipeline's path is ever changed.

### Guards on the policy a team writes
Only Allow statements; actions must be `service:Action` (no bare `*`); `iam:`, `sts:`, `organizations:`, `account:`, `sso:`, `identitystore:` and KMS key administration are refused; resources must be ARNs (no bare `*`). These are input validations, not a policy parser: they catch the obvious escalation paths, and the permissions boundary caps only IAM-level escalation (it denies IAM users and keys, role changes outside the path and removing the boundary). It is allow-all for everything else, so a role's real limit for data and control-plane actions is its inline policy, which a reviewer reads (tf-reviewer checkpoint 2, M2: a service allow-list and account/team-scoped resources are the follow-up). Trust is service principals only, pinned to the account with `aws:SourceAccount`.

## Consequences
- A first role per team waits for a platform/security reviewer; that is the intended cost. The `CODEOWNERS` entries are placeholders (EXCEPTIONS.md), so today this is a checked file name and an ownership rule that nothing enforces on GitHub.
- The boundary is an allow-all ceiling with explicit denies (not a least-privilege list); a role's real limit is its own inline policy, which a reviewer reads.
- The checker still reads code, not plans (ADR 0014): it cannot see an `Allow *` that comes through a variable. The module's validations run at plan time, so such a statement fails the team's own plan; a bypass would need a module bug.
- `eks/cluster` is applied by a platform stack; teams reach a cluster through Kubernetes access entries and Pod Identity, which need roles from `iam/service-role` (`trusted_services = ["pods.eks.amazonaws.com"]`).
- No example team stack calls these two modules yet, so they are not applied on an emulator through a stack; their behaviour is proven by mocked tests and the checker's tests only.

## Revisit when
A team needs cross-account trust or a human-assumable role (a different, reviewed path, not this module); a role module bug is found (add the failing test first); the platform's workload path changes; Conftest on plan JSON is live (then add resource-level IAM rules, ADR 0014).
