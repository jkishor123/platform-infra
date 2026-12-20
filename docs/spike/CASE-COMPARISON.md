# Case brief vs repository: requirement-by-requirement comparison

Checkpoint 6, iteration 1 (2026-12-20). Source: the case brief PDF (2 pages) against `docs/CASE.md` and the repository.
Status: **met** (answered and the evidence exists), **partly** (answered, with an honest limit), **missing**, **contradicted**.
"Evidence level" follows `docs/TESTING.md`. Nothing here was applied to real AWS.

## Deliverables and limits

| # | Requirement (PDF page) | Where answered | Status | Evidence | Action taken or open |
|---|---|---|---|---|---|
| D1 | Written design document, about 3-5 pages (p.2) | `docs/CASE.md` (2,583 words after iteration 2, including two tables and the diagram block) | met | `wc -w` 2,583: about 5 pages at a dense 500-650 words per page including the diagram, about 4 to 5 of text | Iteration 2 replaced inventories, counts and evidence lists with pointers to `docs/TESTING.md`, `docs/EXCEPTIONS.md`, `docs/pci/qsa-checklist.md`, `gitops/README.md`, `docs/adoption/README.md` and the ADRs. All questions, tags, DR-1/DR-2, risks, roadmap and the not-proven statements kept; section numbers unchanged |
| D2 | One architecture diagram of the developer workflow end to end, any format (p.2) | `docs/CASE.md` section 6 (Mermaid) and `docs/diagrams/workflow.mmd` (identical, checked by diff) | met | diff of the two sources is empty | Diagram labels corrected: the environments tree is a folder in this repository (not a second repository), and the secret path is SSM (Secrets Manager mapping is not built) |
| D3 | Short decision records for the two most important decisions: options, choice, trade-offs (p.2) | `docs/CASE.md` section 5: DR-1 pipeline, DR-2 GitOps controller; 17 repository ADRs in `docs/adr/` | met | Both list options (including "do less"), choice, trade-offs, what would change my mind | `docs/PLAN.md` still called ADR-0001/0002 the case records; now marked historical and pointed to DR-1/DR-2 |
| D4 | Short list of assumptions and questions for stakeholders (p.2) | `docs/CASE.md` section 8 | met | 8 assumptions, 6 question groups | none |
| D5 | Ground rule: no tool mandated, justify, do not pick because popular (p.2) | DR-1, DR-2, "What we would not build" | met | options tables with trade-offs | none |
| D6 | Ground rule: prefer reasoning over exhaustive detail; state assumptions where silent (p.2) | Section 8; sections 7 and legend are evidence, not design | met | length, see D1 | none |
| D7 | Time box 3 hours, 60 min discussion (p.1) | n/a | n/a | the repository is far larger than a 3-hour answer; the owner must be able to defend every choice | Risk noted: defendability. `docs/CASE.md` is the reading entry point (README says so) |

## Part 1: self-service infrastructure as code

| # | Requirement | Where answered | Status | Evidence | Action |
|---|---|---|---|---|---|
| 1.1 | How do 80 developers create and change infrastructure through code without tickets? | CASE section 2 flow, team paths `live/<env>/<account>/<team>/<stack>`, catalog modules | met | `scripts/check_team_stacks.py` (72 tests), `local/run-teams.sh` 77 PASS (Moto) | none |
| 1.2 | What does the platform control (and how), and deliberately not control? | CASE section 1 table, rule of thumb, IAM rule | met | CODEOWNERS routing, allowlist script | Tag of the "pipeline, credentials and state layout" row corrected (workflows never ran on GitHub) |
| 1.3 | How changes are proposed, reviewed, planned, applied | CASE section 2 steps 1-4 | partly | workflows linted; never run on GitHub; no ruleset or Environments | tagged "built as code, not enforced" (already honest) |
| 1.4 | Credentials and permissions | CASE "Credentials and permissions" | met | OIDC roles, boundary: mocked tests; exchange never ran | stated |
| 1.5 | State layout and blast radius | CASE "State and blast radius" | met | `run-state.sh` 83 PASS (LocalStack) | none |
| 1.6 | Guardrails: security, cost, compliance | CASE "Guardrails" | met | SCP model, alerts harness, finops tests | enforcement honestly "not proven" |
| 1.7 | How PCI workloads differ | CASE "How PCI workloads differ", `docs/pci/qsa-checklist.md` | partly | dedicated account, `pci-cde` SCP, TGW isolation (table level only); QSA review pending | stated |
| 1.8 | Drift and ownership | CASE "Drift and ownership", `scripts/drift_owners.py` (12 tests), `drift.yml` | partly | drift workflow never ran | stated |
| 1.9 | (extra, brief p.1) rollbacks are manual today | CASE "Rollback of infrastructure", `docs/runbooks/infra-rollback.md` | partly | state-version recovery rehearsed on LocalStack; revert flow never run | stated |

## Part 2: application delivery with GitOps

| # | Requirement | Where answered | Status | Evidence | Action |
|---|---|---|---|---|---|
| 2.1 | Simplest path from "new service" to production | CASE section 3 opening, `gitops/README.md`, golden-path chart | partly | chart linted, examples render; never deployed; "within a day" is a target | Marked "designed target, unmeasured" |
| 2.2 | Repo structure | CASE "Repos" | met | `gitops/` layout, `check_gitops.py` (57 tests) | none |
| 2.3 | Environment promotion | CASE "Promotion and rollback" | partly | non-prod only; no prod folder | stated as designed |
| 2.4 | Secrets | CASE "Secrets" | partly | ExternalSecret + Kyverno path policy; kind run with a fake store; one controller identity can read all teams' parameters | stated under weaknesses |
| 2.5 | Rollbacks | CASE "Promotion and rollback" | met | `git revert` exercised on kind (`demo-flow.sh`, with every push made as the owning user, ADR 0020; see TESTING) | none |
| 2.6 | How teams share a cluster | CASE "Sharing a cluster" | met | AppProject per team, Kyverno 81 expectations plus a flip control | count corrected 80 to 81 |
| 2.7 | Standardised versus team choice | CASE "Standard vs team choice" | met | chart baseline | none |
| 2.8 | How infrastructure and application delivery connect (a database) | CASE "Connecting infrastructure and apps", SSM path contract, `check_gitops.py` | partly | contract is static; no stack applies the database module; no real SSM read | stated |

## Part 3: making it real

| # | Requirement | Where answered | Status | Evidence | Action |
|---|---|---|---|---|---|
| 3.1 | Migration of 12 teams without stopping delivery | CASE "Migration without stopping delivery" (strangler, pilot, waves) | met | design only | none |
| 3.2 | Adoption: how do you know developers like it; what to measure | CASE "Adoption", `scripts/adoption_metrics.py` (56 tests), `docs/adoption/` | partly | script tested on fixtures only; never run on GitHub; targets are targets | Targets worded as targets |
| 3.3 | What not to build in the first 6 months, and why | CASE "What we would not build" | met | | none |
| 3.4 | Top 3 risks and mitigations | CASE "Top 3 risks" | met | | none |
| 3.5 | 90-day roadmap for a team of 6 | CASE "90-day roadmap" | met | staffing split and phases given | none |

## Project requirements (CLAUDE.md) re-checked

| # | Requirement | Status | Evidence |
|---|---|---|---|
| R1 | Exactly two OUs, accounts placed by environment | met | `modules/org/ou`, `modules/org/account`, `run-org.sh` 35 PASS (Moto) |
| R2 | Accounts only through a Terraform module | met | `live/_org`, eight accounts |
| R3 | VPC, IAM and other services as reusable modules via GitHub CI/CD | partly | 23 modules with tests; workflows never run on GitHub |
| R4 | Validate against an emulator | met | nine harnesses; limits in TESTING |
| R5 | No real-AWS testing proposed | met | TESTING sections 1 and 4 disclose the accidental runs and the one approved plan-only run |

## Consistency spot-checks (claims against code)

| Claim | Result |
|---|---|
| `ci.yml` has 11 jobs | true (lint, validate, unit, gitops, six Moto emulator jobs, secret scan) |
| 389 mocked module tests, 13 stack-level tests | true (recounted: 389; 2+3+2+4+2) |
| Per-module counts in TESTING | **wrong for eks (said 50, is 51) and iam/service-role (said 27, is 28)**; table summed to 387; fixed |
| Kyverno 80 cases | **wrong: 81** (`kyverno test` output); fixed in TESTING, CASE, ADR 0013, gitops/README |
| Script test counts | **stale**: check_org_principals 9 (is 14), adoption_metrics 52 (is 56), check_team_stacks 68 in one row (is 72); fixed |
| TESTING header said "checkpoint 3" | stale; now 5 |
| DR-1 said "three workflows" | wrong (six workflow files); fixed |
| Role path `/workload/teams/<team>/` | consistent in CASE, ADR 0016, module README, tests; `/teams/<team>/` appears only where ADR 0016 explains the difference |
| ADRs 0001-0017 present, README lists 0001-0017 | true |
| Eight accounts (2 OUs: prod-core; staging, test, sandbox; four shared) | true (README table) |
| Diagram source in CASE equals `docs/diagrams/workflow.mmd` | true |
| `iam_database_authentication_enabled = true` in RDS module; 395-day retention default; `tf-plan`/`tf-apply` role names; report-only tag policy; 7 Kyverno policies; payments/shop GitOps folders | true (read in code) |
| `docs/PLAN.md` | stale ("no code written yet", "Part 2 design-only"): marked historical |
| ROADMAP sections 1-3 in the future tense | status note added at the top (section 8 untouched) |
| EXCEPTIONS section 6 listed "adoption metrics" as an open gap | clarified: the script exists; real-data runs and ticket/DORA/coverage metrics are the gap |
| Link check (script: every relative markdown link and every backticked repo-looking path in all `*.md`) | 0 broken links; the only unresolved backtick paths are conceptual file names (`iam.tf`, `override.tf`, `.tf.json`, `app/`) |

## Open items that need the owner

1. Length of `docs/CASE.md`: resolved in iteration 2 (2,583 words).
2. Placeholders (account ids, `@your-org` teams, `ztask.com`, repository URL) per `docs/EXCEPTIONS.md` section 5.
3. Never-run items: workflows on GitHub, release workflow, ruleset and Environments, QSA review.
