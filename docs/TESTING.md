# What is tested, where, and what is not

Status as of 2026-12-19. This file is the source of truth for verification claims; other documents link here.

**Owner decision (2026-12-19): no real-AWS testing is planned.** Everything below is verified by static analysis, mocked `terraform test`, a Python model of SCP evaluation, and local emulators (Moto, LocalStack). Behaviour that only real AWS can show is listed as **not tested** and will stay that way unless the owner decides otherwise. Nothing in this repository has been applied to a real AWS account on purpose (see "Real AWS contact" for the two accidental test runs and one approved plan-only run).

## 1. Verification levels

| Level | What it is | What it proves | What it cannot prove |
|---|---|---|---|
| **L0 Static** | `terraform fmt` and `validate`, `tflint`, `checkov` (552 passed, 0 failed, 55 skipped with a written justification, see `EXCEPTIONS.md`), `zizmor` and `actionlint` on workflows, parliament lint of SCP JSON (0 findings), CIDR checker, test-mock guard | Syntax, provider schema, security-lint rules, policy JSON validity (action and condition-key names), no overlapping CIDRs, no test can fall back to real credentials | Behaviour |
| **L1 Mocked `terraform test`** | `mock_provider` runs: no network, no emulator. 17 module suites with 197 tests, plus 11 stack-level tests (identity-center 5, alerts 2, org-alerts 2, github 2) | Plan-time logic: validations, guards, counts, key/ARN wiring, policy statements present with the intended conditions. Guards are **mutation-checked** where they matter (a deliberate break makes a test fail) | That the real provider or AWS accepts the values at apply time; computed values are mock values |
| **L2 SCP model** | `scripts/scp_sim.py` evaluates the rendered SCP JSON against table-driven scenarios (`scripts/tests/test_scp_sim.py`, includes a "every deny statement is exercised" test) | Our *reading* of the policies: which statements deny which actions, exemptions, no accidental lockout of the pipeline | **Not AWS.** Real SCP evaluation (condition-key availability, global-condition semantics, service quirks) is untested |
| **L3 Emulators** | Moto (org, audit, alerts) and LocalStack (baseline, network, state/archive) harnesses in `local/`; each applies the real stacks to an emulator and reads the result back through the AWS API | Resources are created with the configuration we intended, second plan is empty (idempotent), cross-stack wiring works, destroy is blocked where `prevent_destroy` is set | IAM/SCP/bucket-policy enforcement, KMS use, Object Lock enforcement, delivery of anything, packet flow, behaviour of services the emulator lacks (see section 3) |
| **L4 Real AWS** | **None by design.** One approved plan-only run, see section 4 | Provider arguments and data-source reads accepted by the real API for 9 stacks | Anything that happens at apply time |

### Where each level runs

| Level | Local (`make`, `local/run-*.sh`) | GitHub CI (`ci.yml`, no AWS access) | Not run anywhere |
|---|---|---|---|
| L0 Static (fmt, tflint, checkov, module docs, lock-file check, actionlint, zizmor) | yes (`make check`) | yes, jobs `Format, lint, security` and `Validate` | - |
| L1 Mocked `terraform test` | yes | yes, job `Unit tests` | - |
| L2 SCP model and parliament lint | yes | yes, job `Format, lint, security` | - |
| Secret scan (gitleaks) | optional | yes, job `Secret scan` (full history) | - |
| L3 Moto harnesses (org, audit, alerts) | yes | yes, jobs `Emulator: organization / audit / alerts` | - |
| L3 LocalStack harnesses (network, state, baseline) | yes (needs licence token) | **no** (token would have to be a GitHub secret) | - |
| L4 Real AWS | - | **no**, dormant `plan`/`apply`/`drift` workflows skip while `AWS_ENABLED` is unset | the one-off read-only plan of 2026-12-19 was run by hand from a laptop and is not repeatable in CI |

CI has **not yet run on GitHub**: the workflows were linted (`actionlint`, `zizmor`) and the `make check` command was run locally, but the first real run may need timeout or cache adjustments.

## 2. Test inventory (last full gate: `make check` exit 0)

### Mocked `terraform test` (L1)
| Module | Tests | | Module | Tests |
|---|---|---|---|---|
| `org/scp-catalog` | 14 | | `audit/log-archive` | 20 |
| `org/ou` | 6 | | `audit/org-trail` | 7 |
| `org/account` | 8 | | `audit/regional-detection` | 7 |
| `org/scp` | 6 | | `access/identity-center` | 15 |
| `iam/github-oidc` | 17 | | `monitoring/security-alerts` | 15 |
| `state/backend` | 16 | | `monitoring/central-bus` | 3 |
| `baseline` | 8 | | `finops/cost-controls` | 10 |
| `network/vpc` | 20 | | `github/repo-settings` | 13 |
| `network/tgw` | 12 | | **Total (modules)** | **197** |

Script tests (Python, L0/L2): `detect_stacks` 14, `check_cidrs` 12, `plan_summary` 4, `select_changed` 4, `scp_sim` 3 (table-driven, many scenarios each), `check_test_mocks` 2, `check_lock_platforms` 3 (plus a repository-wide check that every provider lock carries two platforms' hashes) and `make docs-check` (module READMEs match the code).

### Emulator harnesses (L3)
| Harness | Emulator | Result | Covers | Does **not** cover |
|---|---|---|---|---|
| `local/run-org.sh` | Moto | 35 PASS | Organization, 2 OUs, 8 accounts, env-to-OU placement and move, SCP/tag-policy attachments, delegated admins, idempotent second plan | SCP enforcement; RAM org sharing, root credentials API, finops budgets/CE (switched off) |
| `local/run-audit.sh` | Moto | 17 PASS | Log-archive bucket (Object Lock config, versioning, SSE-KMS, public-access block, policy shape, key rotation), org trail, Config aggregator off, destroy blocked | Policy evaluation, log delivery, lock enforcement; Security Hub/GuardDuty org enrolment/Access Analyzer (switched off); archive second plan is informational on Moto |
| `local/run-alerts.sh` | Moto | 17 PASS, **8 pattern probes skipped** | Rules per region, targets, CMK, topic and bus policies, subscriptions | **Whether the EventBridge patterns match real CloudTrail events** (Moto has no `test-event-pattern`), delivery, email confirmation |
| `local/run-baseline.sh` | LocalStack | pass | S3 account public-access block, EBS default encryption, password policy, Config recorder | Recording frequency read-back; enforcement |
| `local/run-network.sh` | LocalStack | 76 PASS | Hub TGW options (no default association), 4 VPCs (12 subnets each, IGW, 3 NAT, per-AZ routes, `10/8` to TGW in every table, endpoints, flow logs, emptied default SG, data-tier NACL), two environment route tables with exactly the right associations and propagations | RAM share (switched off), packet flow and real route evaluation, cross-account attachment and association |
| `local/run-state.sh` | LocalStack | 83 PASS | State buckets (Object Lock, logging, replication with Time Control, alarms), archive stack with eu-west-3 replica, `prevent_destroy` really blocks destroy (asserts the error text) | Lock/replication enforcement, alarm firing, log delivery |
| `local/spike.sh` | both | n/a | Produces the capability matrix in `docs/spike/` | |

Run one with `./local/run-<name>.sh` (needs Docker; LocalStack needs the licence token file described in `docs/runbooks/bootstrap.md`; never put the token in the repo).

## 3. Component-by-component

`Y` = proven at that level, `-` = not applicable or not run, **no** = cannot be proven at that level and not tested anywhere.

| Component | L1 mocked | SCP model | Moto | LocalStack | Real plan-only | Not tested anywhere |
|---|---|---|---|---|---|---|
| Org, OUs, accounts (`modules/org`, `live/_org`) | Y | - | Y | - | Y (43 to add) | Real account creation (async, quotas), org import |
| SCP content and rollout | Y | Y | Y (attachments only) | - | Y (in `_org`) | **SCP enforcement**; lockout behaviour of staged rollout |
| GitHub OIDC CI roles, boundary | Y | - | - | - | Y (10 to add, placeholder override) | **OIDC token exchange**, trust-policy evaluation, GitHub environments gating |
| State backend, replication, Object Lock | Y | - | - | Y | Y (129 to add) | Lock and replication enforcement, locking by `use_lockfile` on real S3 |
| Audit archive, KMS, replica | Y | - | Y | Y | Y (43 to add) | Bucket/KMS policy evaluation, replication, log delivery |
| Org trail, GuardDuty, Security Hub, Access Analyzer | Y | - | Partly (switches off) | - | Y (20 to add) | Org enrolment, findings, PCI standard in member accounts |
| Baseline (BPA, EBS encryption, password policy, Config) | Y | - | - | Y | - | Enforcement |
| VPC module (3 AZ, 3 NAT, IGW, endpoints, NACL) | Y (mutation-checked) | - | - | Y | Plan stops at the hub lookup (as designed) | Traffic, NAT/endpoint behaviour, costs |
| Transit Gateway, RAM share, route tables per environment | Y (mutation-checked) | - | - | Y (RAM off) | Y (8 to add) | RAM sharing, cross-account attach, **route isolation under real traffic** |
| Identity Center, permission sets, assignments | Y (15 + 5, guard mutation-checked) | - | **no** (Moto hangs on `ListTagsForResource`) | **no** (no SSO in free tier) | Y (62 to add); presence check deferred to apply | Provisioning, MFA, sign-in, break-glass role naming |
| Root credentials management | Y | - | **no** | - | in `_org` plan | The API itself; `DenyRootUser` vs root sessions |
| Alerts (rules, SNS, KMS, central bus) | Y | - | Y (no pattern probes) | - | Y (44 and 60 to add) | Pattern match on real events, delivery, subscriptions |
| FinOps (budgets, anomaly, tag policy) | Y | - | Tag policy only | - | in `_org` plan | Budgets and Cost Explorer behaviour |
| GitHub repo settings | Y (13 + 2) | - | - | - | Not planned (needs GitHub credentials) | The GitHub provider against GitHub |
| CI scripts (detect stacks, plan summary, drift) | Python tests | - | - | - | - | Workflows running on GitHub |
| Workflows | `actionlint`, `zizmor` | - | - | - | - | Execution |

## 4. Real AWS contact (full disclosure)

1. **Accidental (while building the alerts stack).** A test of the alerts stack mocked only the default provider; two aliased providers fell back to the default credentials and `terraform test` applied to a real account (us-east-1, eu-west-3) twice. The test teardown removed the resources; the read-only check on 2026-12-19 found four KMS keys in `PendingDeletion` (scheduled deletion 2027-01-18) and nothing else of the stack's resource types. **Guard added:** `scripts/check_test_mocks.py` fails the gate if a tested configuration has a provider alias without a mock, and the Makefile runs every check with dummy credentials, no shared credentials file and a dead endpoint.
2. **Read-only checks (approved):** identity, KMS/SNS/EventBridge/IAM listing for the clean-up review.
3. **Plan-only run (approved, 2026-12-19):** `init` and `plan -lock=false` in scratch copies against a standalone account (an IAM user, no Organization, no Identity Center). No apply, no state written. Result: 9 stacks plan cleanly with real provider/API validation; the two VPC stacks fail with "no matching EC2 Transit Gateway" as designed; `ci-roles` refuses the placeholder repo name for real AWS unless overridden; `live/shared/github` not planned.

## 5. How to reproduce

```
make check            # L0 + L1 + scripts + SCP lint, about 2 minutes, never touches AWS (dummy credentials)
make check-fast       # formatting, lint, scripts, workflows only
./local/run-org.sh    # Moto: organization and accounts
./local/run-network.sh  # LocalStack: hub TGW, four VPCs, environment route tables
```
Harness runs are slow to start the first time; they share a provider plugin cache in `.tools/plugin-cache`.
