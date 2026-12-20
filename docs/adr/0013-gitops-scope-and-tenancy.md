# ADR 0013: GitOps layer: static validation first, a `gitops/` folder, one AppProject per team, ApplicationSet from folders

- Status: accepted (owner decision on scope, 2026-12-20: "static validation first; a local `kind` cluster is optional and never in CI"; environments repo is a `gitops/` folder; design details by the platform builder, checkpoint 3)
- Date: 2026-12-20
- Update: the repository layout (one `gitops/env` tree and one ApplicationSet for all teams) is superseded by ADR 0020 (one deploy repository and one ApplicationSet per team). The rest of this ADR stands.

## Context
Part 2 of the case asks how 12 teams ship services to shared EKS clusters without tickets: a golden path, promotion as Git changes, rollback by revert, secrets that never live in Git, and tenant isolation on a shared cluster (`docs/CASE.md` section 3). No cluster exists and no real AWS testing is allowed (owner decision), so this layer must be proven with static checks and, optionally, a throwaway local cluster. Constraints that shape the choice: a PCI part exists (isolation and auditability matter), the platform team is 6 people, `kind` is not EKS (no Pod Identity, no AWS add-ons), and every check must run in CI without a cluster.

## Decisions and options
Each decision was scored against security, governance/PCI, resiliency, scalability, cost, operability (developer friction) and reversibility. H = good for that lens, M = acceptable, L = weak.

### 1. How far to verify (the owner's scope decision, scored here)
| Option | Security | Gov/PCI | Resil. | Scale | Cost | Operab. | Revers. | Result |
|---|---|---|---|---|---|---|---|---|
| A. Static only (schemas, policy tests, a Python rule check) | M: nothing runs | M | n/a | H | H (free) | H | H | Cannot show that Argo CD syncs, that Kyverno really blocks, or that a revert rolls back |
| **B. Static in CI plus an optional developer-run `kind` harness (chosen)** | M-H: policies and sync exercised once, locally | M-H | n/a | H | H (CI free; local minutes) | M: a heavier script to maintain | H | Static checks gate every change; `kind` shows the mechanism works end to end, never in CI |
| C. A real cluster in a sandbox account | H | H | H | M | L: EKS and NAT cost, and real AWS | L | M | Forbidden by the owner's decision; also breaks "no real AWS" |
| D. `kind` in CI | M-H | M-H | L: image pulls, timeouts, flaky | M | M: runner minutes | L | H | Owner decision: cost and flakiness outweigh the proof |

### 2. Where the environment state lives
| Option | Security | Gov/PCI | Resil. | Scale | Cost | Operab. | Revers. | Result |
|---|---|---|---|---|---|---|---|---|
| **A. A `gitops/` folder in this repository (chosen)** | M: one repository's access rules | M: one audit trail, CODEOWNERS per team folder | H | M: one repo for 12 teams is fine; noisy at hundreds | H | H: one review place, one CI | H: moving to B later is a `git filter-repo` | Same layout as a separate repository would use |
| B. A second environments repository | H: separate write permissions, separate approvers | H: a clean prod-only audit repository | H | H | M: a second set of settings and CI | M | M | The better end state for prod and PCI namespaces; not worth a second repository before anything is deployed |
| C. Each team keeps its manifests in its own app repository | L: no central review of what reaches the cluster | L | M | H | H | H for teams | M | Rejected: the platform could not enforce a shape |

### 3. How Applications are created
| Option | Security | Gov/PCI | Resil. | Scale | Cost | Operab. | Revers. | Result |
|---|---|---|---|---|---|---|---|---|
| **A. One ApplicationSet with a git directory generator over `gitops/env/<cluster>/<namespace>/<app>` (chosen)** | H: the project and namespace come from the folder path, not from a file the team edits | H: the path is the audit key | M: one generator is a single point (it is Git, recreated in seconds) | H: a new service is a folder | H | H | H | A team cannot choose another team's project or namespace by editing values |
| B. App-of-apps (a root Application whose children are hand-written Application files) | M: each child declares its own project, so every one is reviewed | M | M | M: one file per app | H | M | H | More boilerplate and a place to make a mistake per service |
| C. Applications created by hand in the UI | L | L | L | L | H | M | L | Rejected: not Git |

### 4. Tenancy on a shared cluster
| Option | Security | Gov/PCI | Resil. | Scale | Cost | Operab. | Revers. | Result |
|---|---|---|---|---|---|---|---|---|
| **A. One AppProject per team, namespace-scoped, no cluster-scoped kinds, one source repository (chosen)** | H | H: a project is a reviewable boundary | H | H | H | M: one more object per team | H | Plus a locked `default` project, because the built-in one allows everything |
| B. One shared project | L: any team can target any namespace | L | M | H | H | H | H | Rejected |
| C. A cluster per team | H | H | H | L | L | L | L | Out of scope (roadmap section 6); PCI keeps its own cluster by design |

### 5. Controller, policy engine and secrets (short, with the reason for each)
| Choice | Why, and the rejected alternative |
|---|---|
| Argo CD (confirms DR-2 in `docs/CASE.md`) | Per-team projects and a UI for 80 developers; Flux is lighter but has a thinner multi-tenant story. Revisit at the DR-2 trigger |
| Kyverno `ValidatingPolicy` (CEL), not `ClusterPolicy` | **Kyverno 1.20 refuses legacy `ClusterPolicy` objects** (checked with the CLI); the new type is the supported one. Alternatives: Pod Security Admission alone (no registry or label rules), OPA Gatekeeper (a second language to run) |
| External Secrets Operator with one `ClusterSecretStore` on the controller's Pod Identity role | Same identity mechanism as ADR 0015 (no OIDC provider). **Limit: one role reads every team's parameters.** Compensation: a Kyverno policy lets an `ExternalSecret` read only `/<its namespace>/...` and only through the platform store; the IAM policy of the controller role should list onboarded team prefixes. Alternative: a `SecretStore` and IRSA role per namespace (strong isolation, an OIDC provider per cluster and one role per team) |
| Golden-path Helm chart in `gitops/templates/service`, values only in `gitops/env` | One template to patch; a team's change is a values file whose only routine edit is `image.tag` |
| Secret path = the catalog convention `/<team>/<service>/<env>/<resource>/<attribute>` | The Terraform modules already publish it (ADR 0012, 0016); `scripts/check_gitops.py` fails if a module and the chart disagree |

## Decision
**1-B, 2-A, 3-A, 4-A, with the choices in section 5.** The platform owns the AppProjects, the ApplicationSet, the Kyverno policies, the chart and the pinned versions (`gitops/versions.env`); a team owns only the values files of its own namespace folder (CODEOWNERS, checked by script). Static checks run in CI and in `make check` (`make gitops-check`: chart lint and render, `kubeconform` with vendored schemas, `kyverno test` with negative controls, and `scripts/check_gitops.py`). `local/run-demo.sh` and `local/run-access.sh` are the optional `kind` runs and are **never** in CI (`run-gitops.sh` was retired; ADR 0020).

## What this proves, and what it does not
- **Static, mocked or simulated (CI):** the manifests are schema-valid for the pinned versions; every Application belongs to a team project that restricts repository, namespace and kinds; no namespace is shared; env folders hold values only; images are tagged and from an allowed registry; the chart output satisfies the baseline policies and the policies reject the bad workloads (81 table-driven cases, plus a flipped-expectation control); the secret paths the chart reads are paths a catalog module instance publishes.
- **`kind` (local, optional):** see `docs/TESTING.md` for what the last run did and did not cover.
- **Not proven anywhere:** EKS specifics (Pod Identity, the VPC CNI, managed add-ons, node groups), real AWS Secrets Manager or SSM reads, IAM scoping of the controller role, the image build and ECR push in the workflow template, the release pull request opened by the bot, and Argo CD or Kyverno behaviour on versions other than the pinned ones. The `kind` cluster uses placeholders for the registry and a fake secret store.

## Consequences
- Adding a team is four reviewed changes: a tenant manifest, an AppProject, CODEOWNERS entries and a folder (the check fails until all exist). Adding a resource kind a team may deploy is a change to the AppProject whitelist (platform + security).
- A bug in the chart reaches every team at once: the chart is versioned in the repository and covered by render and policy checks, but there is no per-chart release process yet.
- Argo CD configures itself from this repository, so a bad change to `gitops/platform` can lock teams out; Git revert restores it, and `kubectl apply -k gitops/platform` is the break-glass.
- Tenant namespaces also enforce the Pod Security `restricted` profile, which overlaps Kyverno's non-root and privilege rules (on `kind` it refuses a root pod before Kyverno does). The overlap is deliberate defence in depth; Kyverno adds what Pod Security cannot say (registry, tag, limits, team label, secret paths).
- The chart supports stateless services and SSM values only. A database password lives in Secrets Manager and is not mapped (the RDS module enables IAM authentication so a service need not hold one); a second store would be needed.

## Revisit when
A prod or PCI namespace is onboarded (move its folder to a separate environments repository, option 2-B, with its own approvers); a team needs a kind outside the whitelist (extend the project, do not widen it); the External Secrets role needs hard isolation (switch to a store and role per namespace); Kyverno or Argo CD changes a policy or CRD API (the pinned versions and vendored schemas make that a visible, reviewed change); GitOps is adopted by more than a dozen teams (a second Argo CD instance or Flux per the DR-2 trigger).
