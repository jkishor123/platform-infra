# AWS multi-account platform (Terraform)

[![ci](https://github.com/jkishor123/platform-infra/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/jkishor123/platform-infra/actions/workflows/ci.yml)

A secure, scalable AWS foundation built as reusable Terraform modules, applied through GitHub Actions, and **validated locally** (mocked tests, a Python SCP model, and the Moto and LocalStack emulators). It also contains the written case deliverable (design document, diagram, decision records, assumptions) for a self-service infrastructure and GitOps platform.

> **Reviewing this repository?** Start with [`docs/CASE.md`](docs/CASE.md) (design document, diagram, two decision records, assumptions), then [`docs/TESTING.md`](docs/TESTING.md) for what is proven and what is not.

> **Verification status in one paragraph.** Nothing here has been applied to a real AWS account, and no real-AWS testing is planned (owner decision 2026-12-19). What is proven is plan-time logic, resource wiring on emulators, and our *model* of SCP evaluation. What is **not** proven anywhere: SCP/IAM/bucket-policy enforcement, GitHub OIDC login, Identity Center provisioning and MFA, Object Lock enforcement, replication, alert delivery, real traffic, anything an EKS or RDS instance does at runtime. The exact split is in [`docs/TESTING.md`](docs/TESTING.md); every deliberate exception is in [`docs/EXCEPTIONS.md`](docs/EXCEPTIONS.md).

## What it builds

- **Two OUs only:** `prod` and `non-prod`. Accounts are created by one Terraform module and placed in the OU by their `environment` (an unknown environment fails closed).

| Account | Placement | Purpose |
|---|---|---|
| `prod-core` | `prod` OU (`pci_scope`) | Production and the card-data environment |
| `staging`, `test`, `sandbox` | `non-prod` OU | Pre-production, testing, experiments |
| `shared-tooling` | org root | Terraform state buckets, CI roles |
| `shared-log-archive` | org root | Write-once-style audit archive with a cross-region replica |
| `shared-security` | org root | Delegated admin for GuardDuty / Security Hub / Access Analyzer, alert topics |
| `shared-network` | org root | Hub Transit Gateway shared to the organization |

- **Guardrails as code:** a catalog of SCPs (staged rollout `off` / `canary` / `nonprod` / `full`, default canary on `sandbox` only), tag policy, budgets and an anomaly monitor, org-wide CloudTrail, GuardDuty, Security Hub, Config.
- **Networking:** a uniform VPC in every environment (3 AZs, 3 NAT gateways, internet gateway, S3/DynamoDB gateway endpoints, interface endpoints, flow logs) attached to **one Transit Gateway with a route table per environment**: prod VPCs reach only prod, non-prod only non-prod. Data subnets also have NACLs against other VPCs.
- **Access:** IAM Identity Center permission sets as code; prod and shared accounts have no standing admin, only a `break-glass` group with no members; member-account root credentials are removed by centralized root access management; no IAM users or long-lived keys anywhere.
- **Regions:** primary `eu-central-1`, backup `eu-west-3`, `us-east-1` only for global-service events and the Organizations API.

## Repository layout

```
modules/     reusable, documented, tested modules
  org/         ou, account, scp-catalog, scp
  iam/         github-oidc (CI roles, permissions boundary), service-role (team catalog: workload role that cannot exist without the boundary)
  state/       backend (encrypted, versioned, locked, replicated, Object Lock)
  baseline/    account hardening (public-access block, EBS encryption, password policy, Config)
  network/     vpc, tgw, workload-sg (security-group baseline: no inbound/outbound by default, no 0.0.0.0/0)
  audit/       log-archive, org-trail, regional-detection
  access/      identity-center
  monitoring/  security-alerts (detections + dead-letter queue), central-bus (only the forwarder role may put events)
  finops/      cost-controls
  github/      repo-settings (rulesets, environments, Actions policy)
  storage/     s3-bucket  (team catalog: private, encrypted, versioned; publishes its name/ARN to SSM)
  messaging/   sqs-queue  (team catalog: encrypted queue + dead-letter queue; publishes URLs/ARNs to SSM)
  database/    rds-postgres  (team catalog: private, encrypted PostgreSQL; RDS-managed master secret; publishes endpoint/ARNs to SSM)
  eks/         cluster  (platform-provided, not callable by teams: private API, CMK-encrypted secrets and logs, IMDSv2, managed add-ons; mocked tests + Moto for cluster and node group only)
live/        root configurations that call modules: one state per account per layer
  _org/ (+ alerts)   non-prod/sandbox/alerts (member-account alert pattern)   shared/{tooling,log-archive,security,network,access,github}   prod/   non-prod/
  non-prod/<account>/<team>/<stack>   team stacks (examples: payments/{uploads,jobs}, shop/{media,orders-queue} in sandbox)
gitops/      application-delivery reference layer (ADR 0013): Argo CD projects and ApplicationSet, Kyverno baseline, golden-path Helm chart, example apps for payments and shop; no cluster exists
network/     cidr-registry.json (VPC address plan) and shared-outputs.json (cross-stack values)
scripts/     CI helpers and checks (organization service-principal guard, stack detection, plan summary, CIDR check, SCP model and lint, test-mock guard, team-stack policy, module release rules, drift routing to owners, GitOps rules, image-tag bump, adoption metrics and their GitHub collector)
local/       emulator compose file and the validation harnesses (run-*.sh)
docs/        PLAN, CASE (design document), TESTING, EXCEPTIONS, adr/, runbooks/, diagrams/, spike/, pci/ (QSA review checklist)
.github/     workflows (CI, plan on PR, apply from main, nightly drift, manual module release, weekly adoption report) and CODEOWNERS
.claude/     project agents (platform-architect, tf-reviewer)
```

## Teams and the module catalog

Product teams work in `live/<env>/<account>/<team>/<stack>/` (two fictional teams, `payments` and `shop`, have example stacks in `sandbox`). A team stack may contain only
`module` blocks that call a **catalog module by git tag** (`git::https://github.com/jkishor123/platform-infra.git//modules/<area>/<name>?ref=<area>-<name>-v<semver>`, ADR 0012), plus
`variable`, `output` and `locals`. The platform-owned `_platform.tf` supplies the AWS provider and `default_tags` (`owner`, `team`) and may not be edited. `scripts/check_team_stacks.py`
enforces this in `make check` and CI (ADR 0014; it checks code, not plans). Team catalog today: `storage/s3-bucket`, `messaging/sqs-queue`, `database/rds-postgres` and `iam/service-role` (its block must sit in `iam.tf`, which platform and security own, and carry the account's permissions boundary: ADR 0016); `eks/cluster` is platform-provided (ADR 0015). Each catalog module publishes connection details
(never secrets) to SSM at `/<team>/<service>/<env>/<name>/<attribute>`.

**Releases (ADR 0012).** One git tag per module, `<area>-<name>-v<semver>`, cut by the manual `release-module.yml` workflow (runs that module's tests, refuses an existing tag, a lower version or a missing `CHANGELOG.md` entry); every catalog module has a `CHANGELOG.md`. **No tag exists yet and the workflow has never run on GitHub.** `local/run-tags.sh` proves offline (a scratch git repository over `file://`, not https) that a team stack's `terraform init` fetches the tagged content and not newer commits. Team stacks are not `terraform init`-ed by `make validate`; `local/run-teams.sh` applies them to Moto with the tagged sources rewritten to local paths.

## Application delivery (GitOps reference layer)

`gitops/` holds what Part 2 of the case describes: one Argo CD AppProject per team (one namespace, only its own deploy repository plus the platform chart, no cluster-scoped kinds), one platform-owned ApplicationSet per team that creates an Application per folder of the team's deploy repository (`<team>-deploy`, ADR 0020), Kyverno baseline policies, the golden-path Helm chart, a workflow template that opens the image-tag pull request, and example apps for `payments` and `shop`. Rollback is a `git revert`. **No cluster exists and nothing has been deployed.** It is checked statically by `make gitops-check` (chart lint and render, `kubeconform` with vendored schemas, `kyverno test` with negative controls, `scripts/check_gitops.py`, which also checks that the secret paths the chart reads are paths a catalog module publishes) and, optionally, on local `kind` clusters with an in-cluster Gitea (`local/run-demo.sh`, `local/run-access.sh`; never in CI; see `docs/TESTING.md` for the last results and what they do not prove). Details: [`gitops/README.md`](gitops/README.md) and [ADR 0013](docs/adr/0013-gitops-scope-and-tenancy.md).

## How changes flow (CI/CD)

**Today (AWS workflows dormant).** `ci.yml` runs on every pull request and again on every push to `main`, with **no AWS access** (no OIDC, dummy credentials): jobs `Format, lint, security`, `Validate`, `Unit tests` and `GitOps manifests` (together exactly `make check`, in parallel), `Emulator: organization`, `Emulator: audit`, `Emulator: alerts`, `Emulator: teams`, `Emulator: tags`, `Emulator: eks` (Moto in Docker) and `Secret scan` (gitleaks). Nothing enforces them: the GitHub repository has no branch ruleset, so pushes to `main` are unprotected by choice (see `docs/EXCEPTIONS.md` section 7). `plan.yml`, `apply.yml` and `drift.yml` are gated on the repository variable `AWS_ENABLED == 'true'`; while it is unset every job skips and none can reach AWS. `adoption-report.yml` (weekly metrics from GitHub data, no AWS, see `docs/adoption/README.md`) is gated on `ADOPTION_REPORT_ENABLED == 'true'` and is dormant too. The LocalStack harnesses (network, state, baseline) are **not** in CI (they need a licence token): run them locally.

**Design once AWS is enabled** (not exercised; there is no real-AWS testing):

1. A pull request changes modules or a `live/` stack. `scripts/detect_stacks.py` selects only the affected stacks.
2. CI runs the checks above plus a **read-only plan** with a plan-only role (GitHub OIDC, no stored keys). The plan summary is posted on the PR.
3. CODEOWNERS routes review by risk: org, SCP, IAM, shared and PCI paths and every `ci.json` need the platform and security owners.
4. Merge to `main` applies from the pipeline with a write role, behind a protected GitHub Environment (prod requires reviewers). Foundation stacks marked `"apply": "manual"` are only planned in CI and applied by a human.
5. A nightly job plans every stack and opens an issue on drift; each drifted stack names its owners from CODEOWNERS (the team for a team stack, platform and security for a platform layer: `scripts/drift_owners.py`); it never applies. To undo a change, see [`docs/runbooks/infra-rollback.md`](docs/runbooks/infra-rollback.md).

The `live/` stacks have no backend block until bootstrap (the state bucket does not exist beforehand): see [`docs/runbooks/bootstrap.md`](docs/runbooks/bootstrap.md).

## Quick start (local, no AWS needed)

```
make check         # everything static and mocked, about 2 minutes: fmt, validate, tflint, checkov, tests, SCP lint, scripts
make check-fast    # formatting, lint, script tests, workflow linters
./local/run-org.sh        # Moto: organization, OUs, accounts, SCP attachments
./local/run-network.sh    # LocalStack: hub TGW, four VPCs, per-environment route tables
./local/run-state.sh      # LocalStack: state buckets and the audit archive with replica
./local/run-teams.sh      # Moto: the example team stacks (bucket and queue modules) and the team-stack policy script
./local/run-tags.sh       # Moto + scratch git repo: a team stack fetches a module by git tag (file://) and the release rules
./local/run-eks.sh        # Moto: EKS module, cluster and node group only (LocalStack has no EKS on our licence)
make gitops-check         # helm, kubeconform, kyverno test, GitOps rules (part of make check; no cluster)
./local/run-access.sh     # OPTIONAL, never in CI: kind cluster zeal-access with Gitea, Argo CD, Kyverno: per-team repository access, deployment and Argo CD refusals (about 20 minutes, pulls images)
```
`make docs` regenerates the input/output tables in every module README; `make docs-check` (part of the gate) fails when one is stale. Dependency updates (actions, CI tools, providers, the Moto image) are done by hand: there is no Dependabot, to keep the Actions tab to the real checks (see `docs/EXCEPTIONS.md`).

Needs Terraform 1.15.x, Python 3 (a venv with checkov, parliament, zizmor and PyYAML lives in `.tools/`), helm, kubeconform and the kyverno CLI for `make gitops-check`, and Docker for the emulators. `make check` runs with dummy credentials and a dead endpoint, so it cannot reach AWS. The LocalStack licence token is read from a local file and must never be committed or pasted anywhere.

## Documentation map

| Read this | For |
|---|---|
| [`docs/CASE.md`](docs/CASE.md) | The design document, diagram, two decision records, assumptions and questions |
| [`docs/TESTING.md`](docs/TESTING.md) | What is tested where (static, mocked, model, Moto, LocalStack) and what is not tested |
| [`docs/EXCEPTIONS.md`](docs/EXCEPTIONS.md) | Checkov skips, emulator-only switches, SCP exemptions, accepted risks, placeholders, open gaps |
| [`docs/adr/`](docs/adr) | Decision records 0001-0020 (account creation, orchestration, OIDC, state, SCPs, audit, access, networking, detection and FinOps, pipeline hardening, module versioning, GitOps scope and tenancy, team-stack policy, EKS module, team IAM roles and databases in the catalog, detection completion and the organization-principal guard, in-cluster git source and app-of-apps, observability stack, one deploy repository per team) |
| [`docs/PLAN.md`](docs/PLAN.md) | The original plan: options considered, scoring and the build order |
| [`docs/runbooks/`](docs/runbooks) | Bootstrap, human access and break-glass, importing an existing organization, state recovery, rolling back an infrastructure change |
| [`docs/spike/SUMMARY.md`](docs/spike/SUMMARY.md) | What each emulator can and cannot do |
| [`CLAUDE.md`](CLAUDE.md) | Binding project requirements and engineering guardrails |

## Diagrams

Three views of the platform. Each image links to the full page, which adds the guardrails table, the access matrix and what stops each attempt.
GitHub shows `.html` files as source, so the links open in a browser only after GitHub Pages is switched on for this repository (Settings > Pages > Deploy from a branch > `main` or your branch, folder `/docs`); until then open the file locally.

| Diagram | Page |
|---|---|
| Organisation: OUs and accounts | [`aws-setup.html`](https://jkishor123.github.io/platform-infra/diagrams/aws-setup.html) · [source](docs/diagrams/aws-setup.html) |
| Connectivity: hub Transit Gateway, one route table per environment | [`aws-setup.html`](https://jkishor123.github.io/platform-infra/diagrams/aws-setup.html) · [source](docs/diagrams/aws-setup.html) |
| Team deployment with Argo CD: repos, projects, namespaces, permissions | [`team-deploy.html`](https://jkishor123.github.io/platform-infra/diagrams/team-deploy.html) · [source](docs/diagrams/team-deploy.html) |

[![Organisation: OUs and accounts](docs/diagrams/aws-org.png)](https://jkishor123.github.io/platform-infra/diagrams/aws-setup.html)

[![Connectivity: hub Transit Gateway](docs/diagrams/aws-network.png)](https://jkishor123.github.io/platform-infra/diagrams/aws-setup.html)

[![Team deployment with Argo CD](docs/diagrams/team-deploy.png)](https://jkishor123.github.io/platform-infra/diagrams/team-deploy.html)

The developer workflow diagram is the Mermaid block in [`docs/CASE.md`](docs/CASE.md) (source: `docs/diagrams/workflow.mmd`). The images are screenshots; regenerate them after changing a page.

## Engineering rules enforced here

No long-lived keys (GitHub OIDC, separate plan and apply roles); remote, encrypted, versioned, locked state with one state per account per layer; pinned Terraform and provider versions with committed lock files; small single-purpose modules with secure defaults; `prevent_destroy` on accounts, state, archive and the hub; changes to org, SCP and OU need CODEOWNERS approval; every significant decision is an ADR.

## Before any real use

Replace the placeholders listed in [`docs/EXCEPTIONS.md`](docs/EXCEPTIONS.md) section 5 (GitHub org/repo, account ids, root-email domain, CODEOWNERS teams, budgets), obtain a QSA review of the `pci-cde` SCP (start from [`docs/pci/qsa-checklist.md`](docs/pci/qsa-checklist.md)), and treat everything marked "not tested" in `docs/TESTING.md` as unverified. Applying anything to real AWS requires the owner's explicit approval; the project instructions forbid it otherwise.
