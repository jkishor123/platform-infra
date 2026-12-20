# Platform design: self-service infrastructure and GitOps

Audience: platform lead and engineering leadership. Scenario: ~80 developers, 12 teams, platform team of 6, AWS (PCI in part), EKS plus old self-managed clusters, Terraform applied only by the platform team (5-day tickets), Jenkins/kubectl deploys.

**Legend** (evidence per component: `docs/TESTING.md`).
- **[built]**: in this repository and checked locally (static analysis, mocked `terraform test`, SCP model, Moto/LocalStack). Nothing was applied to real AWS; one plan-only run is the only real-AWS contact.
- **[built as code, not enforced]**: files exist and pass static checks, but the control is not active on the live GitHub repository (placeholder CODEOWNERS teams, no ruleset, no protected Environments, `apply.yml` never run).
- **[designed]**: proposed here, not built.

## 1. Principles: what the platform controls and what it does not

| The platform **controls** | The platform **deliberately does not control** |
|---|---|
| Account/OU structure and org-wide guardrails (SCPs, logging, regions, tagging, budgets) **[built]**; review by CODEOWNERS **[built as code, not enforced]** | What a team builds inside its own path: which database, queue or bucket, how big, when |
| The *module catalog*: small, versioned, secure-by-default, the only sanctioned way to create a resource **[built: vpc, tgw, baseline, audit, access, s3-bucket, sqs-queue, rds-postgres, service-role, eks]** | Service code, language, internal architecture, release cadence |
| Pipeline, credentials, state layout **[built as code; workflows never run on GitHub]** | Asking permission to change *their own* low-risk resources: no ticket, no platform review |
| The PCI boundary and its extra controls **[built, QSA review pending]** | Team organisation, on-call |

Rule of thumb: **the platform reviews *shape and risk*, not *every change*.** Instantiating a catalog module in the team's own path merges on team review plus automated checks; IAM trust, networking, public exposure, PCI scope or platform code need platform/security owners.

**IAM rule.** Teams never write `aws_iam_role`. A catalog module forces the path prefix `/workload/teams/<team>/` and the permissions boundary, so a team role cannot exceed the boundary or touch platform roles; new roles are requested in `iam.tf`, owned by platform and security (ADR 0016). **[built as code, mocked tests, not enforced on GitHub]** **[designed]**

## 2. Part 1: Self-service infrastructure as code

**Flow (one change, end to end)**, diagram in section 6.
1. A developer edits Terraform in the monorepo path their team owns (`live/<env>/<account>/<team>/<stack>`), instantiating **catalog modules** pinned by git tag (ADR 0012, 0014). **[built: team paths, two example teams, source-allowlist script; tag fetch proven only over `file://`; release workflow never run]**
2. A pull request runs, with a read-only role only: `fmt`, `validate`, `tflint`, `checkov` and a **read-only plan** summarised on the PR. **[built as code; workflows never run on GitHub]**
3. **Review is routed by risk** via CODEOWNERS: team paths are owned by the team; `modules/`, `live/_org`, IAM, networking, PCI paths, `ci.json` and `_platform.tf` also need platform/security. **[built as code, not enforced: placeholder teams, no ruleset]**
4. Merge to `main` applies, from the pipeline only, behind a protected GitHub **Environment** (prod needs reviewers). **[built as code, not enforced: `apply.yml` never run, no Environments]**
5. A nightly **drift** plan opens an issue per difference. **[built as code, never run; owners come from CODEOWNERS]**

**Rollback of infrastructure.** Revert the PR; the pipeline plans and applies the inverse. Every state version is kept (bucket versioning), so a corrupted state can be restored by the platform team. Runbook: [`infra-rollback.md`](runbooks/infra-rollback.md). **[built as code; state recovery tested on LocalStack, the revert flow never run]** Not reversible by Git: destroyed stateful data without a snapshot, deleted KMS keys, Object Lock data, anything recreated with a new ID. The module owner provides backup and restore for those.

**Credentials and permissions [built, not exercised on AWS].** No long-lived keys. GitHub Actions uses **OIDC** to per-account roles: read-only `tf-plan` for PRs, write `tf-apply` that trusts only `main` through the protected environment, with a **permissions boundary**; SCPs deny IAM users and keys. Humans use IAM Identity Center (short sessions, ReadOnly by default) and a break-glass role. Trust policies were checked statically and with mocked tests; the OIDC exchange never ran.

**State and blast radius [built].** One remote state per account **per layer**, per team/stack for workloads: encrypted, versioned, locked, replicated, in a tooling account only the pipeline role can write. A bad apply damages only what one state owns.

**Guardrails.** Preventive: staged SCPs, a boundary on pipeline roles, secure-default modules. Detective: org-wide CloudTrail archive, GuardDuty/Security Hub/Config, alerts on root, break-glass and SCP changes. Cost: budgets, an anomaly monitor, a report-only tag policy. **[all built; SCP enforcement and alert delivery not proven, see section 7, ADR 0006, 0007, 0010]**

**How PCI workloads differ.** They live in a **dedicated account** (`prod-core`, `pci_scope`) in the prod OU with a stricter SCP (`pci-cde`), no standing human admin, flow logs, 13-month log retention and mandatory security review. The shared Transit Gateway has **one route table per environment**, so prod VPCs cannot route to non-prod; data subnets also have NACLs (ADR 0009). **[built; route isolation proven only as table associations in an emulator, not as traffic]** **Honest limits:** nothing forces use of the security-group baseline module, non-prod VPCs reach each other, and `pci-cde` was loosened to fit the uniform network and needs QSA review (`docs/pci/qsa-checklist.md`).

**Drift and ownership.** Every stack has an owner (path plus `owner` tag). Drift goes to the owner and is fixed by PR. Out-of-band resources are flagged by AWS Config, never silently adopted.

## 3. Part 2: Application delivery with GitOps **[built as code, not deployed: no cluster exists; checks are static plus an optional local `kind` run]**

**Simplest path from "new service" to production:** copy the **golden-path template** (Helm chart, values file, CI workflow), push, and the controller takes over; target: first non-prod deploy within a day **[designed target, unmeasured]**. Details: `gitops/README.md`, ADR 0013.

- **Repos.** One *app repo* per service, one **deploy repository per team** (`<team>-deploy`: `<service>/values.yaml` only; only that team writes) and the platform repository (chart, projects, ApplicationSets). App CI builds, pushes the image and **opens a pull request** on the team's deploy repository changing one line, `image.tag` (ADR 0020). **[built as code; workflow template linted, never run; permissions modelled on a local Gitea, not GitHub]**
- **Promotion and rollback.** Promotion is a pull request approved by the owning team (CODEOWNERS of its own repository). **Rollback is `git revert`**; Argo CD also self-heals manual edits. A second approver for PCI namespaces is **[designed]**; no prod folder exists. Revert and self-heal are exercised only by the optional local `kind` run.
- **Secrets.** Never in Git. The chart's `ExternalSecret` reads SSM parameters through External Secrets Operator. One controller identity can read every team's parameters, so a Kyverno policy limits each `ExternalSecret` to `/<its namespace>/...`; the role's IAM scope is not built (`docs/EXCEPTIONS.md`). **[built as code; IAM designed]**
- **Sharing a cluster.** Namespace per team with quota and default-deny NetworkPolicy; **one Argo CD AppProject per team** (one namespace, its own deploy repository plus the platform chart, no cluster-scoped kinds); a platform-owned ApplicationSet per team fixes repository, project and namespace, so a values file cannot target another team. Kyverno baseline policies are table-tested (`docs/TESTING.md`). A separate cluster for card-data workloads is **[designed]**. **[built as code; static checks only]**
- **Standard vs team choice.** *Standard:* deployment mechanism, chart baseline, registry, secret handling. *Team:* language, internals, replicas and resources within limits, cadence.

**Connecting infrastructure and apps (a service needs a database).** The team adds a catalog-module block; the PR plan shows what will be created; the pipeline applies it. The module **publishes details to SSM at `/<team>/<service>/<env>/<name>/<attribute>`**; the chart's `ExternalSecret` reads the same convention. A contract test (`scripts/check_gitops.py`) fails when a module, the chart or an example disagree. **[built, static; never run against AWS]**

## 4. Part 3: Making it real

**Migration without stopping delivery.** Strangler pattern:
1. *Weeks 1-4:* foundation and first modules; the platform team moves onto the pipeline.
2. *Pilot (2 volunteer teams, weeks 5-8):* new services on the golden path; existing Terraform imported into team paths; Jenkins stays for legacy.
3. *Waves (10 teams, 2-3 per month):* by ticket volume: buckets and queues, then databases, then IAM. A category with a module **closes to tickets** after a grace period.
4. *Applications:* new services go straight to GitOps; Jenkins jobs are replaced one by one. Old clusters are not migrated first; Argo CD can deploy to them while they retire.

**Adoption: how we know developers like it.** Outcomes and sentiment, not usage: *lead time* from "I need a database" to usable (5 days now; targets under 1 day, then under 1 hour for catalog items); *ticket volume* by category (target down 70% in 6 months) and the share of changes merged without platform approval; *DORA* change failure rate and time to restore per team; *satisfaction* (a 3-question quarterly pulse); *coverage* (services on Argo CD, resources from catalog modules). Counter-metric: unplanned platform work; tickets falling while "ask in Slack" rises means we moved the bottleneck.

`scripts/adoption_metrics.py` and the survey in `docs/adoption/` **[built]**, never run on GitHub; ticket, DORA and coverage data **[designed]**.

**What we would not build in the first 6 months.** A developer portal (Backstage), Crossplane (Terraform plus Git already close the loop), a custom approval/JIT tool, multi-cluster federation, a service mesh, a deployment UI, and a migration of every legacy cluster.

**Top 3 risks and mitigations.**
1. *Self-service weakens PCI/security control.* Preventive guardrails (SCPs, boundary, secure-default modules, mandatory checks); PCI paths need security review; quarterly access and drift reviews; QSA review before any CDE move.
2. *The golden path is worse than a ticket, or platform review becomes the bottleneck.* Pilot with volunteers, measure lead time and satisfaction from week 1, a same-day SLO for platform PR review, risk-routed review, modules driven by ticket volume.
3. *Migration stalls and two systems run forever.* A hard close date per ticket category, a named owner and burn-down for Jenkins jobs and old clusters, and leadership agreeing that dual-running ends.

**90-day roadmap for a team of 6.** *Days 1-30:* foundation in a non-production organisation (accounts, staged SCPs, OIDC pipeline, state, logging, break-glass), threat model and PCI scoping, first modules, golden-path draft; split 2 foundation, 2 modules and pipeline, 1 GitOps, 1 developer experience and metrics. *Days 31-60:* pilot with 2 teams; database module; Argo CD and SCPs in non-prod; first drift reports; baseline lead time and satisfaction. *Days 61-90:* prod for pilot teams, QSA review, bucket and queue tickets closed, wave 2 onboarded, metrics review and a re-planned next 90 days.

## 5. Decision records

### DR-1: Pipeline: Terraform + GitHub Actions with OIDC, not Atlantis or a hosted platform
**Options.** (A) GitHub Actions + OIDC + Terraform, plan on PR, apply on merge, a small stack-detection script. (B) Atlantis. (C) A hosted platform (Terraform Cloud, Spacelift). (D) Do less: the platform team keeps applying behind a request form.
**Choice: A.** **Why:** GitHub and Terraform are already in use; Actions needs no new server, uses short-lived OIDC credentials (no stored keys), and Environments give the prod approval gate and audit trail. **Trade-offs:** we own a little orchestration (tested scripts, a few workflows); Atlantis gives `atlantis apply` and locking out of the box; hosted tools add policy engines and RBAC at a recurring cost and a new vendor in PCI audit scope. **What would change my mind:** approval flows Actions cannot express, or orchestration outgrowing one owner's attention. Evidence: ADR 0002, 0004, 0005; the workflows have not run on GitHub.

### DR-2: GitOps controller: Argo CD with ApplicationSets, not Flux or push-based deploys
**Options.** (A) Argo CD (ApplicationSets, AppProjects). (B) Flux. (C) Keep push-based CI deploys (Jenkins/`kubectl`/helm) with better templates. (D) Do less: standardise Jenkins only.
**Choice: A.** **Why:** the cluster pulls from Git, so no cluster credential lives in CI, rollback is a revert and drift is visible. Per-team **AppProjects** give 12 teams a tenant-safe view without a portal; ApplicationSets generate apps from a directory convention, so onboarding is a folder, not a ticket. **Trade-offs:** another control plane to run and upgrade, and SSO/RBAC to integrate; Flux is lighter but has a thinner multi-tenant UX, which matters for 80 developers new to GitOps; push deploys are simpler to start but keep credentials in CI and rollbacks manual, the current pain. **What would change my mind:** a platform preference for Flux's controller-per-concern model, or Argo CD operating cost exceeding its UX benefit after six months. Built as code per ADR 0013.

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
  aws -->|4. module publishes DB / queue details| sm[SSM parameters<br/>path convention]
  sm --> eso[External Secrets Operator]
  dev -->|5. app PR| apprepo[(App repo)] --> ci[Build, test, scan,<br/>push image]
  ci -->|opens PR: image tag bump| envrepo[(team deploy repo<br/>payments-deploy: service/values.yaml)]
  envrepo -->|6. Argo CD pulls| argo[Argo CD<br/>AppProject per team]
  argo --> eks[EKS clusters<br/>namespace per team]
  eso --> eks
  aws -.->|CloudTrail, GuardDuty, Config| sec[Security account:<br/>alerts + write-once archive]
  state -.->|nightly drift plan| issue[Drift issue to owning team]
  rollback([Rollback = git revert]) -.-> envrepo
```
Source: `docs/diagrams/workflow.mmd`. Steps 5-6 and the secret path are built as code, not deployed.

## 7. What the repository proves, and what it does not

**Built and checked locally** (counts and evidence per component: `docs/TESTING.md`): everything tagged [built] above, by policy scans, mocked module tests, script tests, Kyverno cases, Moto and LocalStack harnesses and an optional local `kind` run.

**Not proven** (real-AWS testing is out of scope, `docs/TESTING.md`): SCP, bucket and KMS policy enforcement; OIDC authentication; Identity Center sign-in; alert matching and delivery; cross-account Transit Gateway sharing and traffic; replication; **fetching a catalog module by git tag from GitHub** (only over `file://`); **anything EKS or RDS does at runtime**. Not enforced on the live repository: risk-routed review and the apply gate. **Never run:** the workflows on GitHub; no example stack applies a role or database; no cluster exists, so Argo CD and Kyverno ran only on a local `kind` cluster; ticket, DORA and coverage metrics.

**Weaknesses to fix first** (full list: `docs/EXCEPTIONS.md`): QSA review of `pci-cde`; alert stacks in the sandbox account only; the External Secrets role reads every team's parameters (only Kyverno guards it); placeholder account ids and teams; no repository ruleset or Environments.

## 8. Assumptions and questions for stakeholders

**Assumptions (scenario was silent).** Terraform (not OpenTofu); GitHub with Environments; EKS is the target and old clusters retire; one organisation with prod and non-prod OUs (environments inside non-prod are accounts); PCI scope can be isolated to one account; primary region eu-central-1, backup eu-west-3; an SSO provider can connect to Identity Center; 12 teams share one account set per environment unless risk or billing says otherwise.

**Questions I would ask first.**
1. *Security/compliance:* which workloads are in PCI scope, who is the QSA, is a dedicated CDE account acceptable? What log retention applies (we assumed 13 months)?
2. *Finance:* is cost allocated by team or product; are alerts or hard limits wanted? Is the idle cost of a uniform multi-AZ network (about USD 1,200/month estimated) acceptable for non-prod?
3. *Leadership:* how far may the platform step back from low-risk reviews; who owns a team's infrastructure after a reorganisation?
4. *IT:* which identity provider is authoritative; do we have GitHub org admin for rulesets and environments?
5. *Teams:* which ticket types drive the 5-day lead time, and which two teams would pilot?
6. *Operations:* what runs on the old clusters, who owns them, when do they retire?
