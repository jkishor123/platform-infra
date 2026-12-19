# Platform design: self-service infrastructure and GitOps

Audience: platform team lead and engineering leadership. Scenario: ~80 developers, 12 product teams, a platform team of 6, AWS (dev/staging/prod, PCI in part), EKS plus older self-managed clusters, Terraform applied only by the platform team, 5-day ticket lead time, Jenkins/shell/kubectl deployments.

**Legend used throughout:** **[built]** = exists in this repository and was tested locally (emulators or mocked `terraform test`; nothing here has been applied to a real AWS account; one plan-only run is the only real-AWS contact, see docs/TESTING.md); **[designed]** = proposed, not built.

## 1. Principles: what the platform controls and what it does not

The platform team is a **gateway, not a queue**: it owns the *road and the guardrails*, not each trip.

| The platform **controls** (and how) | The platform **deliberately does not control** |
|---|---|
| The account/OU structure, org-wide guardrails: SCPs, mandatory logging, region limits, tagging, budgets. In code, changed only by CODEOWNERS review **[built]** | What a team builds inside its own account boundary and path: which database, queue or bucket, how big, when |
| The *module catalog*: small, versioned, secure-by-default building blocks (VPC, buckets, IAM roles, ...). The only sanctioned way to create a resource **[built: vpc, tgw, baseline, audit, access; designed: db/queue/bucket]** | Service code, language, internal architecture, release cadence |
| The pipeline, credentials and state layout (who can apply what, where) **[built]** | Whether to ask for permission to change *their own* low-risk resources: no ticket, no platform review |
| The PCI boundary and its extra controls | Team org: no platform "approval" of team structure or on-call |

Rule of thumb: **the platform reviews *shape and risk*, not *every change*.** A change that only instantiates a catalog module inside the team's own path with in-policy inputs merges on its owning team's review plus automated checks. A change that touches IAM trust, networking, public exposure, PCI scope or the platform's own code needs the platform/security owners.

## 2. Part 1: Self-service infrastructure as code

**Flow (one change, end to end)** - see the diagram in section 6.
1. A developer edits Terraform in the monorepo path owned by their team (`live/<env>/<account>/<team>/<stack>`), instantiating **catalog modules** pinned to a version. The platform publishes modules; teams consume them. **[stack layout built; per-team paths designed]**
2. A pull request runs, with no credentials beyond a read-only role: `fmt`, `validate`, `tflint`, `checkov`, and a **read-only plan** whose summary is posted on the PR. **[built: detect-stacks selects only the affected stacks, plan role is read-only]**
3. **Review is routed by risk** via CODEOWNERS: team paths are owned by the team; `modules/`, `live/_org`, IAM, networking, PCI paths and `ci.json` also require platform/security. Low-risk team changes need one teammate. **[CODEOWNERS built; team paths designed]**
4. Merge to `main` applies, from the pipeline only, behind a protected GitHub **Environment** (prod requires reviewers; non-prod applies automatically). **[built]**
5. Nightly **drift** plan opens an issue for any difference, tagged to the owning team. **[built as a workflow; the issue routing is designed]**

**Credentials and permissions [built].** No long-lived keys anywhere. GitHub Actions authenticates with **OIDC** to per-account roles: a read-only `tf-plan` role for PRs and a write `tf-apply` role usable only from `main` through the protected environment. Developers never hold cloud credentials for applying; humans use IAM Identity Center with short sessions, ReadOnly by default, and a break-glass role with no standing members. The apply role carries a **permissions boundary** so a stack cannot grant more than the boundary, and the SCPs deny creating IAM users/keys outright.

**State and blast radius [built].** One remote state per account **per layer** (org, baseline, network, audit, workloads), per team/stack for workloads: encrypted, versioned, locked, replicated cross-region, Object-Lock'd. A bad apply can only damage what one state owns. The state buckets live in a dedicated tooling account that only the pipeline role can write.

**Guardrails.** Preventive: SCPs (deny-list over `FullAWSAccess`; rolled out by stage so a mistake does not lock out the organization), a permissions boundary on pipeline roles, mandatory encryption/public-access-block baked into modules. Detective: org-wide CloudTrail to a write-once-ish archive, GuardDuty/Security Hub/Config, alerts on root use, break-glass use, SCP changes. Cost: per-account budgets, an anomaly monitor, report-only tag policy. Shift-left: the same checks run locally and in CI **[all built; see ADR 0006, 0007, 0010]**.

**How PCI workloads differ.** They live in a **dedicated account** (`prod-core`, flagged `pci_scope`) inside the prod OU, with a stricter SCP (`pci-cde`: no peering/VPN/Direct Connect, no public IP at launch), no standing human admin access, all flows logged, 13-month log retention with 3 months hot, and required security review on the account's paths. The shared Transit Gateway has **one route table per environment**, so prod VPCs cannot route to non-prod (and the reverse); data subnets additionally have NACLs that deny other VPCs. **Honest limits:** workload security groups have no platform baseline yet, the three non-prod VPCs can reach each other, route isolation is proven only at the level of table associations in an emulator (not real traffic), and the `pci-cde` SCP was loosened to fit the uniform networking design (internet gateways and TGW attachments are allowed; attaching stays pipeline-only) and needs a QSA review.

**Drift and ownership.** Every stack has an owner (path ownership + `owner` tag, enforced in CI via `default_tags`). Drift is detected nightly, reported to the owner, and fixed by PR; the platform does not fix team drift. Resources created outside Terraform are found by AWS Config and flagged, not silently adopted.

## 3. Part 2: Application delivery with GitOps **[designed; not built locally]**

**Simplest path from "new service" to production:** copy the **golden-path template** (service skeleton + Helm chart + CI workflow), push, and the platform's controller takes it from there. Target: first deploy to a non-prod environment within a day, no ticket.

- **Repos.** One *app repo* per service (code, Dockerfile, chart values) and one *environments repo* (`env/<cluster>/<namespace>/...`) that is the only thing Argo CD watches. App CI builds, tests, scans and pushes an image, then **opens a PR against the environments repo** bumping the tag. Nobody runs `kubectl` against clusters except break-glass.
- **Promotion.** dev -> staging -> prod is a series of PRs (or a bot promotion after checks pass). Prod promotion needs the owning team's approval; PCI namespaces need a second approver. Promotion = merging a Git change, so it is auditable and reversible.
- **Rollback.** `git revert` of the promotion PR (or Argo CD's rollback to the last healthy revision). Progressive delivery (Argo Rollouts) is optional per service, not mandatory.
- **Secrets.** Never in Git. Applications reference **External Secrets Operator** objects that read from AWS Secrets Manager / SSM Parameter Store using IRSA/Pod Identity roles scoped per namespace. Rotation happens in the secret store.
- **Sharing a cluster.** Namespace per team (or per service), an **Argo CD AppProject per team** restricting repos, clusters and namespaces, ResourceQuotas and LimitRanges, default-deny NetworkPolicies, and Pod Security + Kyverno/OPA admission baselines. Workloads handling card data run on a **separate cluster (or at minimum a dedicated node group/namespace set) in the PCI account**.
- **Standardized vs team choice.** *Standard:* the deployment mechanism (Argo CD), chart baseline (probes, resource requests, security context), image scanning and provenance, observability agents, secret handling, labels. *Left to the team:* language and framework, service internals, rollout strategy within the guard-rails, extra charts, release cadence.

**Connecting infrastructure and apps (a service needs a database).** The team adds a catalog-module block (`module "db" { source = ".../rds-postgres?ref=v1.x" ... }`) in its Terraform path; the PR plan shows exactly what will be created; on merge the pipeline applies it. The module **publishes connection details to a conventional path** (Secrets Manager `/<team>/<service>/<env>/db` plus an SSM parameter for the endpoint) and grants the service's IAM role read access. The app's chart declares an `ExternalSecret` pointing at that path. No ticket, no copy-pasting secrets, and the platform's only involvement is the module and its guardrails.

## 4. Part 3: Making it real

**Migration without stopping delivery.** Strangler pattern, by *request type* then by *team*:
1. *Weeks 1-4:* land the foundation and the first catalog modules; platform team migrates its own work onto the pipeline (dogfooding).
2. *Pilot (2 volunteer teams, ~weeks 5-8):* new services on the golden path; their existing Terraform is imported into team paths; Jenkins stays for legacy services.
3. *Waves (remaining 10 teams, 2-3 per month):* order tickets by volume, not difficulty: buckets and queues first (simple, high volume), then databases, then IAM (needs the boundary and review rules). Each ticket category that gets a module is **closed to tickets** after a grace period.
4. *Applications:* new services go straight to GitOps; Jenkins jobs are replaced service by service, behind the same Git revert for rollback. The older self-managed clusters are not migrated first; Argo CD can deploy to them from day one, and they retire on their own schedule.

**Adoption: how we know developers like it.** Measure outcomes and sentiment, not tool usage:
- *Lead time* from "I need a database" to usable (target: 5 days -> under 1 day, then under 1 hour for catalog items).
- *Ticket volume* to the platform team by category (target: down 70% in 6 months) and the share of infra changes merged without platform review.
- *Change failure rate* and *time to restore* (DORA) per team, including failed applies and drift incidents.
- *Developer satisfaction*: a 3-question pulse survey every quarter (NPS-style "would you recommend the platform to a new team"), plus open feedback in a standing office hour.
- *Golden-path coverage*: percentage of services deployed through Argo CD, percentage of resources created through catalog modules.
- Counter-metric: time the platform team spends on unplanned work; if tickets fall but "ask in Slack" rises, we moved the bottleneck, not removed it.

**What we would not build in the first 6 months, and why.** A developer portal (Backstage) and Crossplane control planes: high cost, and Terraform + Git already gives the self-service loop; revisit when catalog usage proves the demand. A custom approval/JIT tool: break-glass and a ticket are enough at this size. Multi-cluster federation, service mesh, and a bespoke deployment UI: they solve scale problems we do not have yet. Cost showback dashboards beyond budgets and tags. Migrating every legacy cluster.

**Top 3 risks and mitigations.**
1. *Self-service weakens PCI/security control.* Mitigation: guardrails are preventive and not advisory (SCPs, boundary, modules with secure defaults, mandatory checks); PCI paths always need security review; quarterly access and drift reviews; the QSA review of the CDE controls and a security-group baseline are completed before any CDE workload moves.
2. *The golden path is worse than a ticket, so adoption stalls (or the platform team becomes the new bottleneck in reviews).* Mitigation: pilot with volunteers, measure lead time and satisfaction from week 1, SLO for platform PR review (same business day), risk-routed review so most changes need no platform reviewer, and a published module roadmap driven by ticket volume.
3. *Migration stalls and we run two systems indefinitely.* Mitigation: a hard "ticket category closes" date per module, an explicit retirement plan for Jenkins jobs and old clusters, and a named owner and burn-down for each; leadership agrees up front that dual-running has an end date.

**90-day roadmap for a team of 6.** *Days 1-30:* foundation in a non-production organization (accounts, SCPs staged to sandbox only, OIDC pipeline, state, logging, break-glass), threat model and PCI scoping with security/compliance, first modules (bucket, queue, role), golden-path template draft. Two engineers on foundation, two on modules/pipeline, one on GitOps (Argo CD on a test cluster), one on developer experience and metrics baseline. *Days 31-60:* pilot with 2 teams; database module; Argo CD in non-prod with the environments repo; promote SCPs to non-prod; first drift reports; baseline lead-time and satisfaction measurements. *Days 61-90:* prod rollout for pilot teams, PCI account controls reviewed by the QSA, ticket categories closed for buckets/queues, wave 2 teams onboarded, first metrics review with leadership and a re-planned next 90 days.

## 5. Decision records

### DR-1: Pipeline: Terraform + GitHub Actions with OIDC, not Atlantis or a hosted platform
**Options.** (A) GitHub Actions + OIDC + Terraform, plan on PR / apply on merge, small custom stack-detection script. (B) Atlantis (self-hosted PR automation). (C) A hosted platform (e.g. Terraform Cloud/Spacelift). (D) Do less: platform team keeps applying, add a request form.
**Choice: A.** **Why:** the company already uses GitHub and Terraform; Actions needs no new server to patch, authenticates with short-lived OIDC credentials (no stored keys, no cluster credentials to guard), and GitHub Environments give the production approval gate and audit trail for free. **Trade-offs:** we write and own a little orchestration (detect affected stacks, plan summaries, drift schedule; about 220 lines of Python/shell plus tests and three workflows); Atlantis gives `atlantis apply` comments and locking out of the box, while hosted tools add policy engines, run history and RBAC at a recurring cost and a new vendor in the PCI audit scope. **What would change my mind:** needing per-run RBAC/approval flows Actions cannot express, or the custom orchestration growing past one owner's attention. Evidence in repo: ADR 0002 (orchestration), ADR 0004 (OIDC topology), ADR 0005 (state), pipeline scripts with tests.

### DR-2: GitOps controller: Argo CD with ApplicationSets, not Flux or pipeline-push deploys
**Options.** (A) Argo CD (app-of-apps/ApplicationSets, AppProjects). (B) Flux. (C) Keep push-based CI deploys (Jenkins/`kubectl`/helm from pipelines) with better templates. (D) Do less: standardize Jenkins only.
**Choice: A.** **Why:** the cluster pulls desired state from Git, so there is no cluster credential in CI, rollback is a Git revert, drift is visible and corrected, and the Argo CD UI and per-team **AppProjects** give 12 teams a visible, tenant-safe view of what is running without building a portal. ApplicationSets generate per-team/per-env apps from a directory convention, so onboarding a service is a folder, not a ticket. **Trade-offs:** Argo CD is another stateful control plane to run and upgrade; its UI/RBAC needs SSO integration; Flux is lighter and more Kubernetes-native-composable, but gives a thinner multi-tenant UX, which matters for 80 developers who are new to GitOps. Push-based deploys are simpler to start but keep credentials in CI and rollbacks manual, which is the current pain. **What would change my mind:** a strong platform preference for Flux's controller-per-concern model, or Argo CD operational cost proving higher than the UX benefit after six months.

## 6. Diagram: developer workflow end to end

```mermaid
flowchart LR
  dev([Developer]) -->|1. PR: catalog module + inputs| repo[(GitHub monorepo<br/>team-owned paths)]
  repo --> checks[CI checks: fmt, validate, tflint,<br/>checkov, read-only plan]
  checks -->|plan summary on PR| dev
  repo -->|2. CODEOWNERS routes review by risk| rev{Team only?<br/>or platform / security}
  rev -->|approved + merge to main| env[GitHub Environment<br/>prod needs reviewers]
  env -->|3. OIDC, short-lived role| apply[tf-apply role<br/>+ permissions boundary]
  apply --> aws[(AWS accounts<br/>non-prod / prod / PCI)]
  apply --> state[(Encrypted, locked,<br/>replicated state)]
  aws -->|4. module publishes DB / queue details| sm[Secrets Manager / SSM<br/>path convention]
  sm --> eso[External Secrets Operator]
  dev -->|5. app PR| apprepo[(App repo)] --> ci[Build, test, scan,<br/>push image]
  ci -->|opens PR: image tag bump| envrepo[(Environments repo)]
  envrepo -->|6. Argo CD pulls| argo[Argo CD<br/>AppProject per team]
  argo --> eks[EKS clusters<br/>namespace per team]
  eso --> eks
  aws -.->|CloudTrail, GuardDuty, Config| sec[Security account:<br/>alerts + write-once archive]
  state -.->|nightly drift plan| issue[Drift issue to owning team]
  rollback([Rollback = git revert]) -.-> envrepo
```
Mermaid renders in GitHub and most Markdown viewers; the same source is in `docs/diagrams/workflow.mmd`.

## 7. What the repository proves, and what it does not

**Built and tested locally:** the organization (two OUs, eight accounts created through one module), staged SCP strategy with a simulator, OIDC-based CI roles, state backends, audit architecture (security account, write-once-style archive with cross-region replica, org trail, GuardDuty/Security Hub/Access Analyzer), a uniform 3-AZ VPC module with a shared Transit Gateway, Identity Center access, security alerts and FinOps controls, GitHub repository settings as code, and the CI gates (about 550 policy-scan checks and about 190 mocked Terraform tests plus Python script tests passing in the last gate run). Emulators used: LocalStack and Moto; mocked `terraform test` for everything.
**Not proven (never applied to real AWS; real-AWS testing is out of scope for this repository, see `docs/TESTING.md`):** that SCPs, bucket/KMS policies and Object Lock actually enforce; OIDC authentication; Identity Center sign-in and MFA; EventBridge patterns matching real CloudTrail events and alert delivery; cross-account Transit Gateway sharing and traffic; replication. No emulator supports several of these (see `docs/spike/SUMMARY.md`). **Not built:** the developer-facing team layer (per-team paths, db/queue/bucket modules), all of Part 2 (GitOps), and metrics collection.
**Known weaknesses to fix first:** QSA review of `pci-cde`; alerts in member and management accounts; real account ids and team names in place of placeholders.

## 8. Assumptions and questions for stakeholders

**Assumptions (scenario was silent).** Terraform (not OpenTofu); GitHub Enterprise or Team with Environments available; EKS is the target and older self-managed clusters are retired over time; a single organization with prod and non-prod OUs (environments inside non-prod are accounts, not OUs); PCI scope can be isolated to a dedicated account; primary region eu-central-1 with eu-west-3 as backup; SSO identity provider can be connected to Identity Center; 12 teams, one account set per environment shared across teams unless risk or billing says otherwise.

**Questions I would ask before starting.**
1. *Security/compliance:* which workloads are in PCI scope today, who is the QSA, and is a dedicated CDE account and network segmentation acceptable? What are the audit evidence and retention requirements (we assumed 13 months, 3 hot)?
2. *Finance:* is cost allocation by team or by product, and what budget guardrails (hard limits vs alerts) are acceptable? Is the idle cost of a uniform multi-AZ network (about USD 1,200/month estimated) acceptable for non-prod?
3. *Engineering leadership:* what is the appetite for removing the platform team from reviews of low-risk changes, and who owns a team's infrastructure when a team is reorganized?
4. *Platform/IT:* which identity provider is authoritative for people and groups, and who administers it? Do we have GitHub org admin access to configure rulesets and environments, and which plan are we on?
5. *Teams:* which ticket types account for most of the 5-day lead time (databases? IAM?), and which two teams would volunteer to pilot?
6. *Operations:* what runs on the self-managed clusters, who owns them, and what is their retirement date? What are the current on-call and incident expectations for the platform?
