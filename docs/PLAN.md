# DRAFT PLAN — AWS Multi-Account Platform + Self-Service IaC/GitOps

Status: **HISTORICAL. This is the original plan of 2026-12-19; it was approved and built.** Where it differs from what exists (for example "Part 2 is design-only", "no code written yet", "ADR-0001 is a case decision record"), `README.md`, `docs/TESTING.md` and `docs/ROADMAP.md` are current. The two case decision records are DR-1 (pipeline) and DR-2 (GitOps controller) in `docs/CASE.md`, backed by ADR 0002/0004/0005 and ADR 0013. Part 2 is now built as code (`gitops/`, ADR 0013) but not deployed.

## 1. What we are building (two layers)

**A. Foundation (your requirements)** — AWS Organization, 2 OUs (`prod`, `non-prod`), accounts created by a Terraform
module and placed in the OU by environment, baseline (VPC, IAM access, logging, guardrails) as reusable modules applied
by GitHub Actions.

**B. Case deliverable (PDF)** — a design document (3–5 pages), one architecture diagram, 2 decision records,
assumptions/questions. Covers: self-service IaC (Part 1), GitOps app delivery (Part 2), migration/adoption/risks/90-day roadmap (Part 3).
Foundation (A) is the concrete, runnable proof of Part 1; Part 2 was design-only in this plan (now built as code, not deployed: see `gitops/`).

## 2. Target architecture

```
AWS Organization (management account — nothing deployed here except org/account/SCP stacks)
├── OU: prod        → prod accounts (incl. PCI/CDE account(s), see Q1)
├── OU: non-prod    → staging, sandbox, test accounts
└── (root-level, outside OUs or in a tiny shared set — see decision D3)
    ├── security/log-archive account  (CloudTrail org trail, Config, GuardDuty delegated admin)
    └── tooling/shared account        (Terraform state bucket + lock, GitHub OIDC trust, module registry/artifacts)
```

Flow: Developer PR → CI (fmt/validate/lint/policy scan/plan, read-only OIDC role) → CODEOWNERS review →
merge to `main` → apply (write OIDC role, GitHub Environment approval for prod) → state in tooling account, per account per layer.

### Repo layout (proposed)
```
modules/
  org/ou/                 # creates the 2 OUs
  org/account/            # create account + move into OU (env -> OU mapping)
  org/scp-baseline/       # SCPs attached per OU
  baseline/               # CloudTrail/Config/budget/alerts/default-deny public S3, EBS enc
  network/vpc/            # multi-AZ VPC, private/public/data subnets, flow logs, endpoints
  iam/github-oidc/        # OIDC provider + plan/apply roles
  iam/access/             # human access roles (SSO permission sets or break-glass)
  (service modules later: rds, s3, sqs, ...)
live/
  _org/                   # management-account stack (OUs, accounts, SCPs)
  prod/<account>/{baseline,network,iam,...}/
  non-prod/<account>/{baseline,network,iam,...}/
local/                    # docker-compose for emulator + validate.sh
.github/workflows/        # plan.yml, apply.yml, drift.yml
docs/                     # PLAN.md, adr/, diagrams, design doc
```
Environment is a **declared input** (`env = "staging"`) → module maps to OU via a lookup (`prod → prod OU`, everything else → `non-prod`). Adding a new env in non-prod = one map entry + one folder.

## 3. Key decisions — options and my recommendation (to become ADRs)

Scored on Security / Governance / Resiliency / Scalability / Cost / Dev friction / Reversibility.

### D1 — How accounts are created  ← ADR-0001
| Option | Pros | Cons |
|---|---|---|
| **A. Plain Terraform `aws_organizations_account` in a module (recommended for start)** | Simple, auditable, fully in Git, emulator-testable, no extra AWS services, matches "account via TF module" | Accounts can't be truly deleted via TF (must set `close_on_deletion=false`, `prevent_destroy`); you build baseline-on-create yourself (assume `OrganizationAccountAccessRole`); email must be unique per account |
| B. Control Tower + AFT | Built-in guardrails, landing zone, account vending pipeline | Heavy (Step Functions/CodePipeline/DynamoDB), slow, opinionated, hard to run locally, cost, lock-in; overkill for ~10 accounts |
| C. Control Tower + Account Factory (console/Service Catalog) | Least code | Click-ops, violates "via terraform", poor audit/reproducibility |

Recommendation: **A**, with a clean seam so we can adopt Control Tower guardrails later. Revisit when accounts > ~30 or compliance demands managed landing zone.

### D2 — Plan/apply orchestration  ← ADR-0002 (basis of DR-1 in `docs/CASE.md`)
| Option | Notes |
|---|---|
| **GitHub Actions + OIDC (recommended)** | No extra server to run/secure, native to GitHub, environments + required reviewers give prod gates, OIDC removes keys. Per-PR plan comment, apply on merge. Needs care: pinned actions, fork-PR safety, concurrency locks |
| Atlantis | Good UX (`atlantis apply` in PR) but a long-lived server with powerful creds = bigger attack surface and ops burden for a 6-person team |
| Terraform Cloud/HCP | Strong policy/run features, but SaaS cost + external trust boundary; PCI reviewers will ask questions |

### D3 — Org layout beyond the 2 OUs
You asked for 2 OUs. Log-archive/security and tooling accounts are best kept **outside both OUs** (directly under root with their own tight SCPs) or in a third OU later. Recommendation: **keep exactly 2 OUs as requested; put the 2 shared accounts at root**, document it, and flag that a `security`/`infrastructure` OU is the usual next step. *Needs your confirmation (Q2).*

### D4 — Terraform vs OpenTofu
Terraform 1.15.x is installed. OpenTofu is license-safe (MPL) and drop-in; Terraform has the larger ecosystem/HCP. Recommendation: **Terraform for now (already installed, no extra friction), keep code OpenTofu-compatible** (avoid TF-only features). Revisit if licensing matters to you.

### D5 — State layout
S3 (versioned, KMS, block public access) in tooling account; native S3 lockfile (`use_lockfile`) instead of DynamoDB if supported by the pinned version. **One state per account per layer** (org / baseline / network / iam / services) = small blast radius, parallel applies, per-layer permissions.

### D6 — Environment → OU policy
- `prod` OU: strict SCPs (deny leaving org, deny disabling CloudTrail/GuardDuty/Config, region allow-list, deny root user, deny public S3).
- `non-prod` OU: same security floor, looser cost/service limits (sandbox budget caps, auto-nuke/TTL idea later).
- PCI: scoped to dedicated account(s) inside `prod` OU, tighter SCPs attached at **account** level, network segmentation, separate state/roles, no shared admin with non-prod.

## 4. Local validation strategy ("real AWS but local")

| Option | Fit |
|---|---|
| **LocalStack** (Docker) | Broadest emulation; has Organizations, IAM, EC2/VPC, S3, STS. Note: recent LocalStack versions may require an account/auth token and some services (Organizations) have been paid-tier — **to verify before depending on it** |
| **Moto server** (Docker/pip) | Free; supports Organizations, IAM, EC2/VPC, S3, STS; fidelity lower on edge cases |
| Terraform built-ins (`validate`, `plan` with mocked providers, `terraform test`) | No emulator needed; catches syntax/wiring |

Plan: **layered checks** — (1) `fmt`/`validate`/`tflint`/`checkov` offline; (2) `terraform test` with mock providers; (3) apply against LocalStack, falling back to Moto if Organizations is gated; (4) CI runs (1)–(3) on every PR.
**Limits (will state in docs):** emulators do not enforce SCPs or real IAM evaluation, don't create real accounts, and only approximate VPC networking. They prove module wiring and plan/apply idempotency, not security enforcement. There is no real-AWS proof: owner decision 2026-12-19 (docs/TESTING.md); one plan-only run was done on a standalone account.

Tools to install (need your OK): `localstack` (or Moto), `tflocal`, `tflint`, `checkov`. Docker is already running.

## 5. Phased work plan (code starts only after approval)

| Phase | Output | Exit check |
|---|---|---|
| 0 | Repo skeleton, pre-commit, versions pinned, emulator up, smoke test | `terraform apply` of a trivial S3 bucket to emulator |
| 1 | `org/ou`, `org/account` modules + `live/_org` (2 OUs, 3 non-prod + 1 prod sample accounts) | Accounts land in correct OU in emulator; `terraform test` passes |
| 2 | `iam/github-oidc`, plan/apply roles, GitHub workflows (plan on PR, apply on merge, env approvals), CODEOWNERS | Workflow dry-run with `act` or lint (`actionlint`); roles least-privilege reviewed |
| 3 | `network/vpc` (multi-AZ, flow logs, endpoints), `baseline`, SCP module | Applies to emulator; checkov clean or documented exceptions |
| 4 | Service modules pattern (e.g. S3, RDS stub) + how teams consume (self-service PR) | Example team PR end-to-end |
| 5 | Case docs: design doc, diagram, DR-1/DR-2 (in CASE.md), assumptions | Matches PDF deliverables 1–4 |

## 6. Case-document outline (3–5 pages)
1. Principles & what platform controls vs doesn't. 2. Part 1 self-service IaC (flow, creds, state/blast radius, guardrails, PCI, drift/ownership).
3. Part 2 GitOps (repo structure, promotion, secrets, rollback, multi-tenancy, infra↔app link e.g. DB request via module PR → outputs to SSM/Secrets Manager → External Secrets).
4. Part 3 migration, adoption metrics (lead time, change-failure rate, ticket volume, dev NPS), not-building list, top 3 risks, 90-day roadmap.
Part 2 tool leaning (to be argued in doc): GitHub Actions for CI, **Argo CD** (app-of-apps/ApplicationSets) or Flux; Backstage/Crossplane deferred (not first 6 months).

## 7. Open questions for you (defaults I'll use if you don't answer)
1. **PCI**: is a dedicated CDE account in `prod` OU acceptable? *(default: yes)*
2. Shared accounts (log-archive, tooling) at org root outside the 2 OUs? *(default: yes)*
3. Do you have a real AWS Organization/management account to eventually point at, or emulator-only for now? *(default: emulator-only)*
4. Primary region and allowed regions? *(DECIDED 2026-12-19: primary eu-central-1, backup eu-west-3; us-east-1 only for global services)*
5. Human access: IAM Identity Center (SSO)? *(default: yes, permission sets via Terraform)*
6. GitHub org/repo name and whether to use GitHub Environments with required reviewers (needs paid plan for private repos). *(default: yes)*
7. Tool installs: OK to `brew install` localstack/tflint/checkov/actionlint (or pip into a venv)? *(default: venv/brew after your OK)*
8. OpenTofu vs Terraform preference. *(default: Terraform)*

## 8. Risks (initial)
- Emulator gating/fidelity (mitigate: Moto fallback, clear limits). 
- Account creation is effectively irreversible (mitigate: `prevent_destroy`, review gate, unique emails via plus-addressing/alias domain).
- Org-wide CI role is a high-value target (mitigate: OIDC subject pinning to repo+branch+environment, separate plan/apply roles, CODEOWNERS on `live/_org`).
- Scope creep into Part 2 build-out (mitigate: Part 2 is design-only).

## 9. Phase 0 status (2026-12-19)
- Emulator decision: **LocalStack primary, Moto fallback** (user-approved). Compose profiles in `local/docker-compose.yml`; run `local/validate.sh moto|localstack`.
- **Moto 5.2.7.dev: PASSED** smoke test (org, 2 OUs, 4 accounts placed by env, SCP attach, no-drift re-plan, destroy). Proves resource wiring only; Moto does not enforce SCPs (unconfirmed).
- **LocalStack 2026.12.0 (free/Hobby token): Organizations is NOT included** — `CreateOrganization` returns 501 "not included within your LocalStack license". Verified 2026-12-19. EC2/VPC and IAM calls work (spot-checked create-vpc, create-role). SCP enforcement is therefore untestable on the free tier.
- **Split decision (hybrid emulators):** org layer (`live/_org`, OUs, accounts, SCP attach) -> **Moto**; account-level modules (VPC, IAM, S3, KMS, baseline) -> **LocalStack**. Revisit if the user buys a paid LocalStack license (then one emulator + `ENFORCE_IAM=1` SCP tests).
- Real SCP enforcement cannot be proven locally. **Owner decision 2026-12-19: no real-AWS testing is planned**, so it stays "modelled, not proven" (docs/TESTING.md).
- Image tags are `latest`; pin by digest once accepted.

## 10. Phase 1 status (2026-12-19) — DONE on emulator
- Built: `modules/org/{ou,account}`, `live/_org` (6 accounts), ADR-0001, ADR-0003, Makefile gates, `local/run-org.sh`.
- Verified: `make check` (fmt, validate, tflint, checkov, 6+8 unit tests) and `make integration` (Moto, 15 checks) green.
- Independent `tf-reviewer` pass fixed: email-domain allow-list (`ztask.com`), `shared` allow-list, PCI-requires-prod, org import safety, OU `prevent_destroy`, "exactly two OUs", harness isolation + stronger assertions, Moto digest pin.
- Open: CODEOWNERS team placeholder; real-AWS behaviour (async creation, quotas, ForceNew attrs) unverified; SCP enforcement not covered (Moto/LocalStack-free). Phase 2 next (OIDC, workflows, state bootstrap).

## 11. Phase 2 status (2026-12-19) — DONE on emulators, reviewed
- Built: `modules/iam/github-oidc` (17 tests), `modules/state/backend` (9), stacks `live/shared/tooling/{state,ci-roles}`, `scripts/` (pipeline logic, 20 tests), workflows `plan|apply|drift`, runbooks `bootstrap`, `state-recovery`, ADR-0002/0004/0005.
- Verified: `make check`, `make integration` (Moto, org layer + pipeline scripts), `make integration-state` (LocalStack: hardening, migration, native lock, deletion recovery, CI roles read back from IAM).
- NOT verified: real OIDC exchange, IAM/bucket/KMS policy evaluation, replication, GitHub environment gates/branch protection, zizmor online audits.
- Phase 3 backlog from the review: SCPs + org-wide CloudTrail/Config (+ alert on role/OIDC-provider creation), state bucket Object Lock + replication alarms, GitHub settings as code, batch approvals, customizable OIDC `sub`/`job_workflow_ref`, S3 access logs to log-archive, VPC/baseline modules, human access (Identity Center).
- Placeholders to replace before any real use: `ztask/platform-infra`, `ci.json` account ids, CODEOWNERS teams, example account emails.
