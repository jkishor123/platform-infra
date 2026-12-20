# What is tested, where, and what is not

Status as of 2026-12-20 (roadmap checkpoint 5). This file is the source of truth for verification claims; other documents link here.

**Owner decision (2026-12-19): no real-AWS testing is planned.** Everything below is verified by static analysis, mocked `terraform test`, a Python model of SCP evaluation, and local emulators (Moto, LocalStack). Behaviour that only real AWS can show is listed as **not tested** and will stay that way unless the owner decides otherwise. Nothing in this repository has been applied to a real AWS account on purpose (see "Real AWS contact" for the two accidental test runs and one approved plan-only run).

## 1. Verification levels

| Level | What it is | What it proves | What it cannot prove |
|---|---|---|---|
| **L0 Static** | `terraform fmt` and `validate`, `tflint`, `checkov` (886 passed, 0 failed, 91 skipped with a written justification, see `EXCEPTIONS.md`), `zizmor` and `actionlint` on workflows, parliament lint of SCP JSON (0 findings), CIDR checker, test-mock guard, **GitOps layer:** `helm lint`/`template`, `kubeconform -strict` with vendored schemas, `kyverno test` (81 cases) and `scripts/check_gitops.py` | Syntax, provider schema, security-lint rules, policy JSON validity (action and condition-key names), no overlapping CIDRs, no test can fall back to real credentials | Behaviour |
| **L1 Mocked `terraform test`** | `mock_provider` runs: no network, no emulator. 23 module suites with 389 tests, plus 13 stack-level tests run by `make unit` since checkpoint 5 (they existed before but were not in the gate): identity-center 3, security alerts 2, org alerts 2, **sandbox (member) alerts 4**, github 2 | Plan-time logic: validations, guards, counts, key/ARN wiring, policy statements present with the intended conditions. Guards are **mutation-checked** where they matter (a deliberate break makes a test fail) | That the real provider or AWS accepts the values at apply time; computed values are mock values |
| **L2 SCP model** | `scripts/scp_sim.py` evaluates the rendered SCP JSON against table-driven scenarios (`scripts/tests/test_scp_sim.py`, includes a "every deny statement is exercised" test) | Our *reading* of the policies: which statements deny which actions, exemptions, no accidental lockout of the pipeline | **Not AWS.** Real SCP evaluation (condition-key availability, global-condition semantics, service quirks) is untested |
| **L3 Emulators** | Moto (org, audit, alerts) and LocalStack (baseline, network, state/archive) harnesses in `local/`; each applies the real stacks to an emulator and reads the result back through the AWS API | Resources are created with the configuration we intended, second plan is empty (idempotent), cross-stack wiring works, destroy is blocked where `prevent_destroy` is set | IAM/SCP/bucket-policy enforcement, KMS use, Object Lock enforcement, delivery of anything, packet flow, behaviour of services the emulator lacks (see section 3) |
| **L4 Real AWS** | **None by design.** One approved plan-only run, see section 4 | Provider arguments and data-source reads accepted by the real API for 9 stacks | Anything that happens at apply time |

### Where each level runs

| Level | Local (`make`, `local/run-*.sh`) | GitHub CI (`ci.yml`, no AWS access) | Not run anywhere |
|---|---|---|---|
| L0 Static (fmt, tflint, checkov, module docs, lock-file check, team-stack policy script, drift-owner routing, actionlint, zizmor) | yes (`make check`) | yes, jobs `Format, lint, security` and `Validate` (**`Validate` does not `terraform init` team stacks**: they call modules by git tag and CI has no network path to GitHub for it; they are covered by the policy script, the `teams` harness and the `tags` harness, see section 3) | - |
| L0 GitOps static (`make gitops-check`: helm, kubeconform, kyverno test and apply, `check_gitops.py`, its tests) | yes (also inside `make check`) | yes, job `GitOps manifests` (pinned helm, kubeconform and kyverno archives with sha256; no network at check time, schemas are vendored) | **Execution on GitHub** (the job has never run) |
| L1 Mocked `terraform test` | yes | yes, job `Unit tests` | - |
| L2 SCP model and parliament lint | yes | yes, job `Format, lint, security` | - |
| Secret scan (gitleaks) | optional | yes, job `Secret scan` (full history) | - |
| L3 Moto harnesses (org, audit, alerts, teams, tags, eks) | yes | yes, jobs `Emulator: organization / audit / alerts / teams / tags / eks` (`tags` uses a throwaway git repository on the runner over `file://`, no GitHub access) | - |
| L3 `kind` harness (`local/run-gitops.sh`: Argo CD, Kyverno, External Secrets on a throwaway cluster) | yes, optional, about 10 minutes, pulls images | **no, by owner decision** (cost and flakiness) | - |
| L3 LocalStack harnesses (network, state, baseline) | yes (needs licence token) | **no** (token would have to be a GitHub secret) | - |
| Release workflow (`release-module.yml`, manual) | its rules: `scripts/release_module.py` tests and `local/run-tags.sh`; the file: `actionlint`, `zizmor` | **not run**: it is `workflow_dispatch` only and needs GitHub (it creates a tag) | **Execution on GitHub** (never run) |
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
| `iam/github-oidc` | 17 | | `monitoring/security-alerts` | 26 |
| `state/backend` | 16 | | `monitoring/central-bus` | 8 |
| `baseline` | 8 | | `finops/cost-controls` | 10 |
| `network/vpc` | 20 | | `github/repo-settings` | 13 |
| `network/tgw` | 12 | | `storage/s3-bucket` | 19 |
| `network/workload-sg` | 26 | | | |
| `messaging/sqs-queue` | 19 (15 plan-mode, 4 mocked apply) | | `eks/cluster` | 51 (46 plan-mode, 5 mocked apply) |
| `iam/service-role` | 28 (plan-mode) | | `database/rds-postgres` | 33 (30 plan-mode, 3 mocked apply) |
| | | | **Total (modules)** | **389** |

Script tests (Python, L0/L2): `check_org_principals` 14 (negative controls: removed service principal, policy type and delegated principal, a literal in `main.tf`, a tfvars override, a workflow override, a code dependency missing from the allowlist; an addition is only a notice), `check_gitops` 57 (a negative control per rule family; 7 deliberate breaks of the script, all caught), `adoption_metrics` 56 (a negative control per rule: platform-path PRs excluded from the self-service share, platform approval counted, self-approval and comment-only reviews not counted, empty input, timezone-naive and negative durations refused; the drift parser is tied to the text `drift.yml` and `drift_owners.py` really produce; 16 deliberate breaks of the script, all caught), `drift_owners` 12 (last-match-wins control, unowned, injection and trailing-newline refusals; the last one was found by these tests), `bump_image_tag` 7 (only one line changes), `detect_stacks` 18 (4 new for team stacks), `check_team_stacks` 72 (a negative control per rule, incl. the IAM rules; the script was mutation-checked: 17 deliberate breaks in checkpoint 1 and 9 more in checkpoint 2, all caught), `release_module` 16 (every release rule has a failing test; 10 deliberate breaks, all caught; a trailing-newline bypass of the version and module patterns was found by these tests and fixed), `check_cidrs` 12, `plan_summary` 4, `select_changed` 4, `scp_sim` 3 (table-driven, many scenarios each), `check_test_mocks` 2, `check_lock_platforms` 3 (plus a repository-wide check that every provider lock carries two platforms' hashes) and `make docs-check` (module READMEs match the code).

GitOps static checks (`make gitops-check`): `helm lint` and `template` of 2 examples; `kubeconform -strict` over 14 rendered resources and 20 platform resources, plus 3 invalid fixtures that must be rejected; `kyverno test` 81 expectations over 7 `ValidatingPolicy` objects (each bad fixture breaks exactly one rule) and a control that flips every expectation and requires failure (**needed**: with a wrong match condition `kyverno test` reported every case as an "Excluded" pass); `kyverno apply` of the policies over the rendered chart (must be clean) and over the bad workloads (must fail).

### Emulator harnesses (L3)
| Harness | Emulator | Result | Covers | Does **not** cover |
|---|---|---|---|---|
| `local/run-org.sh` | Moto | 35 PASS | Organization, 2 OUs, 8 accounts, env-to-OU placement and move, SCP/tag-policy attachments, delegated admins, idempotent second plan | SCP enforcement; RAM org sharing, root credentials API, finops budgets/CE (switched off) |
| `local/run-audit.sh` | Moto | 17 PASS | Log-archive bucket (Object Lock config, versioning, SSE-KMS, public-access block, policy shape, key rotation), org trail, Config aggregator off, destroy blocked | Policy evaluation, log delivery, lock enforcement; Security Hub/GuardDuty org enrolment/Access Analyzer (switched off); archive second plan is informational on Moto |
| `local/run-alerts.sh` | Moto | 39 PASS, **8 pattern probes skipped** | Rules per region (9, 8, 8 incl. the new detections; Identity Center rule only in the regional instances), targets, dead-letter queues (SSE, 14 days, wired on every target), CMK, topic and bus policies (incl. the forwarder-role `ArnLike` condition), subscriptions; **member stack** (sandbox) applied after a Moto reset: forwarder role under `/workload/` with the permissions boundary, two targets per rule, empty second plan | **Whether the EventBridge patterns match real CloudTrail events** (Moto has no `test-event-pattern`), delivery, email confirmation |
| `local/run-baseline.sh` | LocalStack | pass | S3 account public-access block, EBS default encryption, password policy, Config recorder | Recording frequency read-back; enforcement |
| `local/run-network.sh` | LocalStack | 76 PASS | Hub TGW options (no default association), 4 VPCs (12 subnets each, IGW, 3 NAT, per-AZ routes, `10/8` to TGW in every table, endpoints, flow logs, emptied default SG, data-tier NACL), two environment route tables with exactly the right associations and propagations | RAM share (switched off), packet flow and real route evaluation, cross-account attachment and association |
| `local/run-state.sh` | LocalStack | 83 PASS | State buckets (Object Lock, logging, replication with Time Control, alarms), archive stack with eu-west-3 replica, `prevent_destroy` really blocks destroy (asserts the error text) | Lock/replication enforcement, alarm firing, log delivery |
| `local/run-teams.sh` | Moto | 77 PASS (+ 2 SKIP lines for the DLQ redrive-allow policy) | The policy script accepts the repository and rejects 7 deliberate violations (resource, branch ref, relative source, extra provider, edited `_platform.tf`, non-layer stack, reserved team); the 4 example team stacks (`payments/uploads`, `payments/jobs`, `shop/media`, `shop/orders-queue`) apply, converge and have an empty second plan; buckets: name, SSE-S3, public-access block, versioning, ACLs off, lifecycle, deny-only TLS policy, owner/team tags, SSM parameters equal the outputs, plain-HTTP `PutObject` denied, non-empty bucket not destroyable; queues: DLQ wiring and `maxReceiveCount`, SSE-SQS on both, TLS-deny policy, retention, tags, 4 SSM parameters | Fetching a module by git tag (sources are rewritten to local paths in the scratch copy; `run-tags.sh` covers tags over `file://`); the DLQ redrive-allow policy (Moto never returns it; the scratch module copy drops that resource, mocked tests cover it); CMK/KMS use; policy evaluation beyond the one HTTP probe |
| `local/run-tags.sh` | Moto (plan only) | 24 PASS | A scratch git repository with the modules; the release rules on a real history (first release, tag exists, no changelog entry, version not greater, path traversal all refused); a copy of `payments/uploads` with its source rewritten to `git::file://<scratch>//modules/storage/s3-bucket?ref=<tag>`: `terraform init` fetches the tagged content byte for byte, re-resolves when the ref changes, does **not** fetch the newer unreleased HEAD, fails for a missing tag; validate; plan against Moto (9 to add) | **https access to GitHub** (it uses `file://`: auth, rate limits, TLS, redirects), the workflow itself, tag protection, any apply |
| `local/run-eks.sh` | Moto | 23 PASS | The EKS module's cluster, node group, 2 KMS keys (rotation), log group (365 days, CMK), 2 IAM roles (path, boundary, trust), launch template (IMDSv2 required, hop 1, encrypted gp3 volume), 4 SSM parameters, all through the real module code with the Moto gaps dropped in a scratch copy (add-ons, access entries, managed-policy attachments, security-group parameter) | **Add-ons, access entries, Pod Identity, node join, anything that runs on a real control plane or node**; envelope encryption working; key and IAM policy evaluation; second plan is informational (Moto's node group and launch-template read-back differ) |
| `local/run-gitops.sh` | kind (not Moto or LocalStack) | 41 PASS (about 9 minutes; the second consecutive green run. Its first runs exposed three harness bugs: an Argo CD message wording, a root pod refused by Pod Security Admission rather than Kyverno, and a PASS counter lost in pipe subshells) | Pinned External Secrets, Kyverno and Argo CD charts (sha256-checked) on a `platform-gitops-local` cluster; the platform manifests applied from a scratch copy; the ApplicationSet generates the two apps from an in-cluster git repository and both sync Healthy; the chart's Deployment runs 2 replicas under the baseline policies; the ExternalSecret materialises a Secret from the (fake) store; Kyverno **admission** denies a `latest` tag, a foreign registry, a missing team label and another team's secret path while admitting a compliant pod (a root container is refused too, but by Pod Security Admission first: the namespace enforces the `restricted` profile, so Kyverno's own non-root rule is proven by the CLI tests only); Argo CD refuses an Application for another namespace, another repository and the `default` project; a release commit (made by `bump_image_tag.py`) changes one line and rolls out, `git revert` rolls it back, the other team is untouched; Argo CD self-heals a manual edit | **EKS** (Pod Identity, VPC CNI, add-ons, node groups), real SSM or Secrets Manager (a `fake` store replaces it), the controller role's IAM scope, the HPA (no metrics-server: the harness turns it off), the image build and ECR push, the release pull request, SSO and the UI; any version other than the pinned ones; the registry and port are rewritten in a scratch copy (a public image replaces the placeholder ECR image) |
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
| Alerts (rules, SNS, KMS, central bus, DLQs; member stack) | Y (26 + 8 + 13 stack tests; patterns, forwarder-role condition and DLQ wiring mutation-checked: 18 deliberate breaks, all caught after one weak assertion was strengthened) | - | Y (no pattern probes) | - | Y (44 and 60 to add; before the checkpoint-5 additions) | Pattern match on real events (**including every checkpoint-5 detection**), delivery, subscriptions, whether the bus policy accepts the forwarder role by `aws:PrincipalArn`, whether the member `tf-apply` role may create the stack |
| Workload security-group baseline (`network/workload-sg`) | Y (26; 12 deliberate breaks caught after two missing tests were added; an ingress whole-port-range break is an equivalent mutant, subsumed by the SSH rule) | - | - (no stack applies it; Moto does not enforce rules) | - | - | Rule enforcement and packet flow; anything using the group |
| Organization principal guard (`scripts/check_org_principals.py`) | Python tests (14, negative controls) | - | - | - | - | A removal made outside the repository (a `-var` on a laptop, the GitHub UI); plans are not read |
| FinOps (budgets, anomaly, tag policy) | Y | - | Tag policy only | - | in `_org` plan | Budgets and Cost Explorer behaviour |
| GitHub repo settings | Y (13 + 2) | - | - | - | Not planned (needs GitHub credentials) | The GitHub provider against GitHub |
| Team stacks: layout, CODEOWNERS, provider file, source policy (`scripts/check_team_stacks.py`, ADR 0014) | Python tests (72, mutation-checked) | - | Y (`run-teams.sh` runs it on the repository and on 7 violations) | - | - | Plans (the script reads code, not plans); a bypass nobody thought of; CODEOWNERS enforcement on GitHub (no ruleset) |
| Catalog module `storage/s3-bucket` | Y (19, 12 guards mutation-checked) | - | Y (4 example stacks; tag fetch in `run-tags.sh`) | - | - | Fetch over https from GitHub; SSE-KMS path on an emulator; policy evaluation (except one HTTP probe), replication |
| Catalog module `messaging/sqs-queue` | Y (19, 10 guards mutation-checked) | - | Y (2 example stacks; redrive-allow policy excluded) | - | - | DLQ redrive-allow policy on an emulator; message flow, SSE/KMS behaviour, policy evaluation |
| Catalog module `eks/cluster` (platform-provided, ADR 0015) | Y (51; about 35 deliberate breaks of guards and arguments, all caught except one `depends_on` ordering that tests cannot see) | - | Partly (`run-eks.sh`: cluster, node group, keys, log group, roles, launch template) | - | - | **Everything real EKS does**: add-ons, access entries, Pod Identity, node join, CNI/CoreDNS health, ordering of add-ons and nodes, key policies working, public/private endpoint reachability |
| Catalog module `iam/service-role` (ADR 0016) | Y (28; 15 deliberate breaks, all caught) | - | - (no example stack yet) | - | - | Role assumption, boundary evaluation, SCP interplay; **an applied role through a team stack on an emulator** |
| Catalog module `database/rds-postgres` | Y (33; 24 deliberate breaks, all caught) | - | - (no example stack yet) | - | - | Anything RDS does: IAM authentication, forced TLS, Multi-AZ failover, backups and snapshots, secret rotation, deletion protection, Performance Insights |
| Module release (`release-module.yml`, `release_module.py`, changelogs, tags) | Python tests (16) | - | Y (`run-tags.sh`, `file://`) | - | - | Workflow execution; tag creation through the GitHub API; **https fetch from GitHub**; tag protection (no ruleset) |
| CI scripts (detect stacks, plan summary, drift) | Python tests | - | - | - | - | Workflows running on GitHub |
| Adoption metrics (`scripts/adoption_metrics.py`, `collect_pr_export.sh`, `adoption-report.yml`, `docs/adoption/`) | Python tests (56) on fixture exports; `actionlint`, `zizmor` on the workflow | - | - | - | - | **Any real GitHub data**: the collector's `gh` calls and JSON shapes were never run; the weekly workflow never ran; CODEOWNERS teams are placeholders; GitHub-only data (no tickets, Slack, DORA), small samples |
| Drift routing to owners (`scripts/drift_owners.py`, wired into `drift.yml`) | Python tests (12) incl. the real CODEOWNERS over every real stack | - | - | - | - | The workflow running; GitHub notifying a real team (teams are placeholders) |
| Infrastructure rollback runbook (`docs/runbooks/infra-rollback.md`) | - | - | - | - | - | **The procedure itself** (no pipeline has run; only state-version recovery was rehearsed, `run-state.sh`) |
| GitOps platform manifests (AppProjects, ApplicationSet, tenants, store) | schemas + `check_gitops.py` | - | - | - | **kind**: sync, project boundaries, tenancy (`run-gitops.sh`) | A real cluster, EKS, SSO, the real repository URL, multi-cluster destinations |
| Kyverno baseline policies (7) | `kyverno test` 81 cases + flip control, `kyverno apply` over chart output | - | - | - | **kind**: admission denials | Behaviour on EKS system namespaces beyond the exempt list; policy exceptions; upgrades |
| Golden-path chart and examples | `helm lint`/`template`, kubeconform, policy apply, rules | - | - | - | **kind**: both examples Healthy (HPA off) | HPA, Pod Identity, ingress, real images |
| Infra-to-app secret contract (module `ssm_prefix`/attributes vs chart vs examples) | `check_gitops.py` (8 negative controls and 1 positive) | - | - | - | **kind**: ExternalSecret reads the path from a fake store | A real SSM read, IAM permission to read it |
| Release workflow template (`gitops/templates/service/workflow/release.yml`) and `bump_image_tag.py` | `actionlint`, `zizmor`, Python tests (7) | - | - | - | - | The workflow running: build, ECR push, GitHub App token, the pull request |
| Workflows | `actionlint`, `zizmor` | - | - | - | - | Execution |

## 4. Real AWS contact (full disclosure)

1. **Accidental (while building the alerts stack).** A test of the alerts stack mocked only the default provider; two aliased providers fell back to the default credentials and `terraform test` applied to a real account (us-east-1, eu-west-3) twice. The test teardown removed the resources; the read-only check on 2026-12-19 found four KMS keys in `PendingDeletion` (scheduled deletion 2027-01-18) and nothing else of the stack's resource types. **Guard added:** `scripts/check_test_mocks.py` fails the gate if a tested configuration has a provider alias without a mock, and the Makefile runs every check with dummy credentials, no shared credentials file and a dead endpoint.
2. **Read-only checks (approved):** identity, KMS/SNS/EventBridge/IAM listing for the clean-up review.
3. **Plan-only run (approved, 2026-12-19):** `init` and `plan -lock=false` in scratch copies against a standalone account (an IAM user, no Organization, no Identity Center). No apply, no state written. Result: 9 stacks plan cleanly with real provider/API validation; the two VPC stacks fail with "no matching EC2 Transit Gateway" as designed; `ci-roles` refuses the placeholder repo name for real AWS unless overridden; `live/shared/github` not planned.

4. **Unauthenticated calls to public endpoints (checkpoint 1, 2026-12-20).** While debugging the `teams` harness by hand, two `terraform` runs in a scratch directory were started in a shell where `AWS_ENDPOINT_URL` was not set. The dummy key `test` (provider override file) was sent to the public STS and SQS endpoints and refused with `InvalidClientTokenId` (HTTP 403). No real credential was involved, nothing could authenticate, nothing was created, and the harness itself always sets the emulator endpoint.

## 5. How to reproduce

```
make check            # L0 + L1 + scripts + SCP lint, about 2 minutes, never touches AWS (dummy credentials)
make check-fast       # formatting, lint, scripts, workflows only
./local/run-org.sh    # Moto: organization and accounts
./local/run-network.sh  # LocalStack: hub TGW, four VPCs, environment route tables
./local/run-teams.sh    # Moto: example team stacks (bucket, queue) and the team-stack policy script, about 15 minutes
./local/run-tags.sh     # Moto + a scratch git repository: a team stack fetches a module by git tag over file://, about 2 minutes
./local/run-eks.sh      # Moto: EKS cluster module (cluster and node group only), about 2 minutes
make gitops-check       # GitOps static checks (needs helm, kubeconform, kyverno, PyYAML), under a minute
./local/run-gitops.sh   # OPTIONAL kind harness, never in CI: about 10 minutes, pulls images from quay.io, ghcr.io, reg.kyverno.io, docker.io; creates and deletes only the cluster platform-gitops-local
```
Harness runs are slow to start the first time; they share a provider plugin cache in `.tools/plugin-cache`.
