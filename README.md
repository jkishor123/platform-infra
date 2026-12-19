# AWS multi-account platform (Terraform)

[![ci](https://github.com/jkishor123/platform-infra/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/jkishor123/platform-infra/actions/workflows/ci.yml)

A secure, scalable AWS foundation built as reusable Terraform modules, applied through GitHub Actions, and **validated locally** (mocked tests, a Python SCP model, and the Moto and LocalStack emulators). It also contains the written case deliverable (design document, diagram, decision records, assumptions) for a self-service infrastructure and GitOps platform.

> **Reviewing this repository?** Start with [`docs/CASE.md`](docs/CASE.md) (design document, diagram, two decision records, assumptions), then [`docs/TESTING.md`](docs/TESTING.md) for what is proven and what is not.

> **Verification status in one paragraph.** Nothing here has been applied to a real AWS account, and no real-AWS testing is planned (owner decision 2026-12-19). What is proven is plan-time logic, resource wiring on emulators, and our *model* of SCP evaluation. What is **not** proven anywhere: SCP/IAM/bucket-policy enforcement, GitHub OIDC login, Identity Center provisioning and MFA, Object Lock enforcement, replication, alert delivery, real traffic. The exact split is in [`docs/TESTING.md`](docs/TESTING.md); every deliberate exception is in [`docs/EXCEPTIONS.md`](docs/EXCEPTIONS.md).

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
  iam/         github-oidc (CI roles, permissions boundary)
  state/       backend (encrypted, versioned, locked, replicated, Object Lock)
  baseline/    account hardening (public-access block, EBS encryption, password policy, Config)
  network/     vpc, tgw
  audit/       log-archive, org-trail, regional-detection
  access/      identity-center
  monitoring/  security-alerts, central-bus
  finops/      cost-controls
  github/      repo-settings (rulesets, environments, Actions policy)
live/        root configurations that call modules: one state per account per layer
  _org/ (+ alerts)   shared/{tooling,log-archive,security,network,access,github}   prod/   non-prod/
network/     cidr-registry.json (VPC address plan) and shared-outputs.json (cross-stack values)
scripts/     CI helpers and checks (stack detection, plan summary, CIDR check, SCP model and lint, test-mock guard)
local/       emulator compose file and the validation harnesses (run-*.sh)
docs/        PLAN, CASE (design document), TESTING, EXCEPTIONS, adr/, runbooks/, diagrams/, spike/
.github/     workflows (plan on PR, apply from main, nightly drift) and CODEOWNERS
.claude/     project agents (platform-architect, tf-reviewer)
```

## How changes flow (CI/CD)

**Today (AWS workflows dormant).** `ci.yml` runs on every pull request and again on every push to `main`, with **no AWS access** (no OIDC, dummy credentials): jobs `Format, lint, security`, `Validate` and `Unit tests` (together exactly `make check`, in parallel), `Emulator: organization`, `Emulator: audit`, `Emulator: alerts` (Moto in Docker) and `Secret scan` (gitleaks). Nothing enforces them: the GitHub repository has no branch ruleset, so pushes to `main` are unprotected by choice (see `docs/EXCEPTIONS.md` section 7). `plan.yml`, `apply.yml` and `drift.yml` are gated on the repository variable `AWS_ENABLED == 'true'`; while it is unset every job skips and none can reach AWS. The LocalStack harnesses (network, state, baseline) are **not** in CI (they need a licence token): run them locally.

**Design once AWS is enabled** (not exercised; there is no real-AWS testing):

1. A pull request changes modules or a `live/` stack. `scripts/detect_stacks.py` selects only the affected stacks.
2. CI runs the checks above plus a **read-only plan** with a plan-only role (GitHub OIDC, no stored keys). The plan summary is posted on the PR.
3. CODEOWNERS routes review by risk: org, SCP, IAM, shared and PCI paths and every `ci.json` need the platform and security owners.
4. Merge to `main` applies from the pipeline with a write role, behind a protected GitHub Environment (prod requires reviewers). Foundation stacks marked `"apply": "manual"` are only planned in CI and applied by a human.
5. A nightly job plans every stack and opens an issue on drift; it never applies.

The `live/` stacks have no backend block until bootstrap (the state bucket does not exist beforehand): see [`docs/runbooks/bootstrap.md`](docs/runbooks/bootstrap.md).

## Quick start (local, no AWS needed)

```
make check         # everything static and mocked, about 2 minutes: fmt, validate, tflint, checkov, tests, SCP lint, scripts
make check-fast    # formatting, lint, script tests, workflow linters
./local/run-org.sh        # Moto: organization, OUs, accounts, SCP attachments
./local/run-network.sh    # LocalStack: hub TGW, four VPCs, per-environment route tables
./local/run-state.sh      # LocalStack: state buckets and the audit archive with replica
```
`make docs` regenerates the input/output tables in every module README; `make docs-check` (part of the gate) fails when one is stale. Dependency updates (actions, CI tools, providers, the Moto image) are done by hand: there is no Dependabot, to keep the Actions tab to the real checks (see `docs/EXCEPTIONS.md`).

Needs Terraform 1.15.x, Python 3 (a venv with checkov, parliament and zizmor lives in `.tools/`), and Docker for the emulators. `make check` runs with dummy credentials and a dead endpoint, so it cannot reach AWS. The LocalStack licence token is read from a local file and must never be committed or pasted anywhere.

## Documentation map

| Read this | For |
|---|---|
| [`docs/CASE.md`](docs/CASE.md) | The design document, diagram, two decision records, assumptions and questions |
| [`docs/TESTING.md`](docs/TESTING.md) | What is tested where (static, mocked, model, Moto, LocalStack) and what is not tested |
| [`docs/EXCEPTIONS.md`](docs/EXCEPTIONS.md) | Checkov skips, emulator-only switches, SCP exemptions, accepted risks, placeholders, open gaps |
| [`docs/adr/`](docs/adr) | Decision records 0001-0011 (account creation, orchestration, OIDC, state, SCPs, audit, access, networking, detection and FinOps, pipeline hardening) |
| [`docs/PLAN.md`](docs/PLAN.md) | The original plan: options considered, scoring and the build order |
| [`docs/runbooks/`](docs/runbooks) | Bootstrap, human access and break-glass, importing an existing organization, state recovery |
| [`docs/spike/SUMMARY.md`](docs/spike/SUMMARY.md) | What each emulator can and cannot do |
| [`CLAUDE.md`](CLAUDE.md) | Binding project requirements and engineering guardrails |

## Engineering rules enforced here

No long-lived keys (GitHub OIDC, separate plan and apply roles); remote, encrypted, versioned, locked state with one state per account per layer; pinned Terraform and provider versions with committed lock files; small single-purpose modules with secure defaults; `prevent_destroy` on accounts, state, archive and the hub; changes to org, SCP and OU need CODEOWNERS approval; every significant decision is an ADR.

## Before any real use

Replace the placeholders listed in [`docs/EXCEPTIONS.md`](docs/EXCEPTIONS.md) section 5 (GitHub org/repo, account ids, root-email domain, CODEOWNERS teams, budgets), obtain a QSA review of the `pci-cde` SCP, and treat everything marked "not tested" in `docs/TESTING.md` as unverified. Applying anything to real AWS requires the owner's explicit approval; the project instructions forbid it otherwise.
