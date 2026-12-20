# Roadmap: closing the gap between the repository and the case study

**Status: APPROVED by the owner on 2026-12-20 for autonomous execution (see section 5). Progress is recorded in section 8.**
Sections 1-3 are the original specification and are written in the future tense; packages A-E are built (see section 8 for results). Owner decision still in force: no real-AWS testing. Everything below is verified by static checks, mocked `terraform test`,
Moto/LocalStack and (for the GitOps layer only) an optional local `kind` cluster. `docs/TESTING.md` stays the source of truth for
what is proven where.

## 1. Why

The case (`docs/CASE.md`) asks for 80 developers to provision infrastructure and deploy applications themselves. The repository
proves the platform *foundation* (accounts, SCPs, OIDC, state, audit, network, access, alerts, CI). It does not yet show the
developer-facing layer: no team paths, no catalog modules for the common tickets (buckets, queues, databases, IAM, clusters),
no policy that makes risk-routed review real, and Part 2 (GitOps) is design only. This roadmap closes those gaps in value order.

## 2. Decisions already made (owner, 2026-12-20)

| Topic | Decision | Consequence |
|---|---|---|
| Module versioning (ADR 0012) | **One git tag per module** (e.g. `storage-s3-bucket-v1.2.0`) | Team stacks pin `source = "git::...//modules/storage/s3-bucket?ref=<tag>"`. Platform-internal stacks may keep relative paths |
| GitOps example scope (ADR 0013) | **Static validation first; a local `kind` cluster is optional and never in CI** | CI cost and flakiness outweigh the extra proof; `kind` is a developer-run harness |
| Team-stack enforcement (ADR 0014) | **A source-allowlist script** | Simple, testable now; it inspects code, not plans (stated as a limit) |
| First catalog modules | **`s3-bucket`, `sqs-queue`, plus an `eks` cluster module** (then `iam-role`, `rds-postgres`) | High-volume tickets first, as in the case's migration order |
| Environments repo | **A `gitops/` folder in this repository**, not a second repository | One place to review; the layout is the same as a separate repo would use |
| Example teams | **`payments` and `shop`**, paths under `live/non-prod/` | Fictional; two teams show isolation between teams |

### What `kind` can and cannot prove (corrects an expectation)
`kind` is a generic local Kubernetes. It **can** run Argo CD, AppProjects, ApplicationSets, Kyverno policies, External Secrets
Operator (with a fake/Kubernetes secret store) and the golden-path chart. It **cannot** test the EKS Terraform module: EKS is an
AWS-managed service, and IAM/Pod Identity, node groups, the VPC CNI and managed add-ons do not exist on `kind`. The EKS module is
verified by mocked `terraform test` only. The checkpoint-0 spike (`docs/spike/SUMMARY.md`) found that LocalStack returns a licence
error for EKS on the owner's tier, and Moto implements clusters and node groups but not add-ons, access entries or Pod Identity.

## 3. Work packages

Effort: S = under a day, M = 1-3 days, L = a week. "Verified by" names the highest level reachable without real AWS.

### A. Make `docs/CASE.md` accurate (S)
1. Retag claims that overstate: review routing and the protected `apply` gate are *built as code, not enforced on the live repo*
   (CODEOWNERS teams are placeholders, no ruleset or environments exist, `apply.yml` has never run).
2. Remove the stale "alerts in management accounts" weakness (built); update the DR-1 line count (~250 lines + a 7-job `ci.yml`).
3. Add infrastructure rollback (revert PR plus state version history) to Part 1; add the rule that teams create IAM roles only
   through a catalog module that enforces a path prefix and the permissions boundary.
4. Trim to about 5 pages (cut section 7, tighten migration and metrics).
**Accept:** every `[built]` claim names its verification level; link check passes; word count about 2,500.

### B. Developer self-service layer (Part 1)
- **B1 Team paths (S).** Convention `live/non-prod/<account>/<team>/<stack>` with teams `payments` and `shop`; a reserved-names list
  (`network`, `baseline`, ...) so a team cannot shadow a platform layer; CODEOWNERS entry per team; `detect_stacks.py` understands
  the layout. **Accept:** tests for path parsing, reserved names, owner lookup.
- **B2 Catalog modules (M each).** Secure defaults, mocked tests (mutation-checked where a guard matters), generated README
  (`make docs`), and a conventional output: connection details published to `/<team>/<service>/<env>/<name>` in Secrets Manager/SSM.
  Order: `storage/s3-bucket`, `messaging/sqs-queue`, `eks/cluster`, then `iam/service-role` (path prefix + boundary) and
  `database/rds-postgres`.
  - `eks/cluster` scope: managed node groups, add-ons (vpc-cni, coredns, kube-proxy, pod-identity-agent), access entries, envelope
    encryption of secrets with a CMK, encrypted control-plane logs, IMDSv2, private-endpoint-only option for PCI. Checkov skips
    documented as usual. **Verified by:** mocked tests (mutation-checked guards) and static checks. Spike result: no LocalStack (licence),
  Moto too partial for add-ons/access entries/Pod Identity; an optional Moto harness for cluster + node group only, if cheap, with
  its limits stated. EKS runtime behaviour is listed as unproven in `docs/EXCEPTIONS.md`.
- **B3 Team-stack policy (M, ADR 0014).** `scripts/check_team_stacks.py`: in team paths only `module` blocks whose `source`
  matches the catalog pattern with a semver-style `?ref=` tag, plus `variable`/`output`/`locals`; no `resource`, `provider`,
  `terraform_data`, `local-exec`, no relative or foreign sources. **Accept:** table-driven tests with a negative control per rule;
  wired into `make check` and CI. **Limit stated:** it checks code, not plans.
- **B4 Per-module releases (M, ADR 0012).** A manual (`workflow_dispatch`) workflow that runs one module's tests and creates its tag;
  a CHANGELOG convention. **Accept:** `terraform init` of a team stack resolves a tagged module from a local `git::file://`
  repository in an emulator harness (proves the mechanism offline); workflow passes `actionlint`/`zizmor`.
- **B5 Drift routing and rollback runbook (S).** A script maps a drifted stack path to its CODEOWNERS owners for the drift issue;
  `docs/runbooks/infra-rollback.md`. **Accept:** script tests on fixtures.

### C. GitOps reference layer (Part 2, ADR 0013) (M-L)
Layout under `gitops/`: `platform/` (Argo CD bootstrap, one AppProject per team, an ApplicationSet per environment, Kyverno baseline,
External Secrets store), `templates/service/` (golden-path chart and CI workflow), `env/<cluster>/<namespace>/` (payments and shop
example apps, image-tag bumps as the only change).
- **Static (in CI):** `helm lint`/`template`, `kubeconform` with pinned CRD schemas, `kyverno test` (CLI v1.20.0 installed locally in
  `.tools/bin` after a sha256 check; CI must pin the archive by checksum; `argocd` CLI not needed), and a Python check that every
  Application belongs to a team AppProject whose destinations and source repos restrict it, and that no namespace is shared.
- **Infra-to-app contract test:** the secret path a catalog module publishes equals the path the chart's `ExternalSecret` reads.
- **Optional local `kind` harness** (`local/run-gitops.sh`, never in CI): installs pinned Argo CD, applies the bootstrap, syncs the
  examples, checks health, and proves a `git revert` rolls back. **Accept:** static checks green in CI; `kind` run documented with
  its result and what it does not prove (EKS specifics, real IAM, real Secrets Manager).

### D. Adoption metrics (S-M)
`scripts/` plus a weekly report workflow computing from GitHub data: PR lead time per path, share of changes merged without
platform review (via CODEOWNERS), drift incidents per owner; a quarterly survey template in `docs/`. **Accept:** tests on fixture
data; metric definitions match `CASE.md`.

### E. PCI and detection leftovers (M-L)
Workload security-group baseline module; QSA review checklist for `pci-cde` and the CDE controls; the missing detections in
ADR 0010 (Identity Center membership changes, root sessions, tampering with alert rules, `OrganizationAccountAccessRole` use);
alerts stack for member accounts; central-bus restriction to the forwarder role and dead-letter queues; CI guard against removing
organization service principals. **Verified by:** mocked tests and Moto where it supports the API; unprovable items stay listed in
`docs/EXCEPTIONS.md`.

## 4. Sequence and checkpoints

| Checkpoint | Content | Stop and report when |
|---|---|---|
| 0 | A; spike: are `kind`, `helm`, `kubectl`, `kubeconform`, `kyverno` available; does Moto/LocalStack support EKS | Findings and the revised plan are written |
| 1 | B1, B2 (`s3-bucket`, `sqs-queue`), B3 | Gate green; two teams show end to end |
| 2 | B2 (`eks`, `iam/service-role`, `rds-postgres`), B4 | Gate green; offline tag-resolution harness passes |
| 3 | B5, C | Static GitOps checks green; `kind` run documented or explicitly skipped |
| 4 | D | Metrics tests green |
| 5 | E | Gate green; every unproven item listed |
| 6 | Compare the finished repository with the case brief (PDF), list every mismatch, fix, repeat | An iteration finds no actionable mismatch, or the owner stops it |

## 5. How it is executed (owner instruction, 2026-12-20)
**Mode: autonomous.** Each checkpoint is built by its own agent. A checkpoint is *OK* when `make check` exits 0 (verified by the
orchestrator, not taken from the agent's report), new harnesses pass, docs match the evidence, and the independent `tf-reviewer`
review of that checkpoint's Terraform has no unresolved HIGH finding (HIGH findings are fixed and re-reviewed; MEDIUM findings are
fixed or recorded in `docs/EXCEPTIONS.md` with a reason). **When a checkpoint is OK, wait 60 seconds, then start the next.** If a
checkpoint cannot be made OK after a reasonable number of fix attempts, stop and report; do not skip it. Checkpoint 6 repeats until
an iteration finds nothing actionable, or the owner interrupts.

**LocalStack:** use it where it helps, if the licensed features are available with the owner's existing token (never paste, echo,
or commit it; scripts read `~/.config/localstack/token`). If a feature is not available, fall back to Moto or mocked tests and say so.

**Rules that never relax**
1. No real AWS access of any kind; dummy credentials only; every `terraform test` provider alias mocked (the repo guard enforces it).
2. Each significant choice gets an ADR (options, score against the lenses, pick, what would change my mind) *before* its code.
3. Do not commit or push; the owner does. Do not run `terraform apply` anywhere but an emulator scratch copy.
4. Docs (`README.md`, `docs/TESTING.md`, `docs/EXCEPTIONS.md`, `docs/CASE.md`) are updated at each checkpoint so no claim exceeds its
   evidence; every claim names its verification level.
5. Stop only the containers you started (compose profiles `moto`/`localstack`); never put any credential in the repository.

## 6. Out of scope (as in the case)
Backstage, Crossplane, a service mesh, a custom approval tool, multi-cluster federation, migrating every legacy cluster, and any
real-AWS testing.

## 7. Risks to this roadmap
- **Scope.** A to E is several weeks of work. Mitigation: checkpoints; each one leaves the repository coherent.
- **Emulator gaps (resolved by the spike).** LocalStack: EKS is not in the owner's licence. Moto: no add-ons, access entries or Pod
  Identity, and `--access-config` is ignored. So the EKS module is proven only by mocked tests and static checks; the plan says so.
- **Kyverno CLI provenance.** Downloaded with a sha256 match against the release's own checksum file (integrity, not authenticity).
  CI must pin its own checksum; consider verifying the sigstore bundle if time allows.
- **`kind` is not EKS.** Mitigation: the docs state what it proves and what it does not.
- **Module tags need the real repository URL.** Sources use the `jkishor123/platform-infra` URL; the offline harness uses a local
  git repository so tests do not depend on GitHub.

## 8. Progress log
(Updated by the orchestrator after each checkpoint.)
| Checkpoint | Result | Gate | tf-reviewer | Notes |
|---|---|---|---|---|
| 0 | OK (2026-12-20) | `make check` exit 0, 552 checkov passed, verified by the orchestrator | n/a (no Terraform changed) | CASE.md fixed (about 2,900 words); spike: **LocalStack with the owner's token does not include the EKS service** (licence error), **Moto implements clusters and node groups only** (no add-ons, access entries or Pod Identity), so the `eks/cluster` module is verified by mocked tests and static checks only; kind, helm, kubectl, kubeconform installed, Kyverno CLI v1.20.0 downloaded to `.tools/bin` (checksum matched the release file); Docker running, no kind cluster yet |
| 1 | OK (2026-12-20) | `make check` exit 0 (609 checkov passed, 68 skipped, run twice by the orchestrator); `local/run-teams.sh` on Moto: 77 PASS; 56 checker tests | 2 HIGH fixed, 3 MEDIUM recorded | HIGH-1: comment inside `${ }` hid a `resource` from `check_team_stacks.py` (reproduced, now rejected, test added). HIGH-2: checker now runs before any AWS access in `plan.yml` (from the base commit) and `apply.yml`. Also fixed: committed `.terraform/` rejected; CODEOWNERS for `modules/storage` and `modules/messaging`. Recorded in EXCEPTIONS (not fixed): hand-written tokenizer, self-declared `data_classification`, tag immutability (checkpoint 2). Not proven: module fetch by git tag |
| 2 | OK (2026-12-20) | `make check` exit 0 (738 checkov passed, 81 skipped; run again after fixes); `run-tags.sh` 24 PASS and `run-eks.sh` 23 PASS (orchestrator ran both); mocked tests: eks 51, iam 28, rds 33 | 2 HIGH fixed, 2 MEDIUM fixed, rest recorded | HIGH-1: a heredoc inside `${ }` hid a `resource` from the checker (reproduced by the reviewer; now rejected, tested). HIGH-2: dot-directories were skipped by the checker but planned by `detect_stacks.py` (now rejected, tested). Fixed: `kms:` wildcards/lowercase in `iam/service-role` (now a use-only allow-list), EKS `public_access_cidrs` accepted `0.0.0.0/1` and `/0` forms (prefix >= /8), non-ASCII crash, hash functions. ADR 0016 claim "boundary is the real ceiling" corrected. Recorded in EXCEPTIONS, not fixed: inline-policy deny-list, release workflow approval gate and split token, EKS cross-account access entries, RDS log-group key. Deviation: role path is `/workload/teams/<team>/`. Not proven: EKS runtime, RDS/IAM behaviour, tag fetch over https, the release workflow on GitHub |
| 3 | OK (2026-12-20) | `make check` exit 0 (738 checkov passed, 81 skipped; rerun after fixes); `local/run-gitops.sh` on kind (orchestrator ran it): 41 PASS, exit 0, cluster deleted afterwards; Kyverno table tests now 81 expectations | no HIGH; 2 MEDIUM fixed, 6 recorded | Fixed: Kyverno `require-non-root` let a pod-level `true` hide a container-level `false` (reproduced, regression fixture added); chart probe path was injected unquoted into a flow mapping (host/IMDS probe; now quoted and pattern-checked in the schema). Recorded in EXCEPTIONS, not fixed: ExternalSecret `sourceRef` bypass (latent), cross-team ECR images and no signature check, NetworkPolicy 443 to anywhere and no Pod Identity egress, `check_gitops.py` gaps (`*.yml`, five CODEOWNERS paths, wide AppProject whitelists), release template pushes before scanning, no Kyverno/ESO HA. Built: `drift_owners.py` (drift issue names owners), `docs/runbooks/infra-rollback.md`, `gitops/` layer, ADR 0013, job `GitOps manifests` (11 CI jobs). Not proven: EKS, real Secrets Manager/SSM, the CI job and `drift.yml` on GitHub |
| 4 | OK (2026-12-20) | `make check` exit 0 (738 checkov passed; rerun after fixes); adoption tests 56, 16 of 16 mutations caught (agent), 4 regression tests added by the orchestrator | no HIGH; 4 MEDIUM fixed, LOW recorded | Fixed: a deleted author, bot/`app/` or underscore login, or odd file name killed the whole weekly report (now `ghost`/skipped/unclassified); gh zero-time `0001-` closed dates; roster logins compared case-sensitively (inflated self-service share); rename/copy/delete hid a platform-owned old path (now `unclassified`, never self-service). Limits recorded in `docs/adoption/README.md`. Built: `adoption_metrics.py`, `collect_pr_export.sh`, dormant `adoption-report.yml` (`ADOPTION_REPORT_ENABLED`), survey template. Not proven: real `gh --json` shapes, the workflow on GitHub; CODEOWNERS teams are placeholders so the shares mean nothing yet |
| 5 | OK (2026-12-20) | `make check` exit 0 (886 checkov passed, 91 skipped; rerun after fixes); `local/run-alerts.sh` on Moto: 39 PASS (orchestrator ran it); principal-guard tests 14; mocked tests: security-alerts 26, central-bus 8, workload-sg 26, sandbox alerts stack 4 | 1 HIGH fixed, MEDIUM recorded | HIGH: `check_org_principals.py` bypassed four ways (commented decoy variable block, trailing-comment literal in `main.tf`, `*_override.tf`, `TF_CLI_ARGS`/`-var-file`); reproduced by the reviewer, now fixed with comment-aware parsing, single-definition rule, override-file ban and CLI-args scan, 5 regression tests; ADR 0017 and the QSA checklist reworded (guard is a hint, CODEOWNERS is the control). QSA rows 1.3, 8.2.2, 10.4 corrected where they overstated. Recorded, not fixed: region-SCP exemption too wide, tamper rule cannot report its own disabling plus coverage gaps, bus condition is a naming convention, Identity Center rule placement, `workload-sg` prefix lists/egress. Not proven: pattern matching on real CloudTrail events, `aws:PrincipalArn` for cross-account PutEvents, delivery. `CASE.md` at 3,200 words |
| 6 | OK (2026-12-20), two iterations | `make check` exit 0 after each (886 checkov passed, 91 skipped), verified by the orchestrator; `docs/spike/CASE-COMPARISON.md` holds the requirement table (about 22 met, 13 partly, 0 missing, 0 contradicted) | n/a (docs) | Iteration 1: stale counts fixed (eks 51, iam 28, Kyverno 81, script tests), workflow count and pipeline tag corrected, unproven figures worded as targets, diagram now shows a folder in this repo and SSM, `docs/PLAN.md` marked historical, 0 broken links in about 80 .md files. Iteration 2: the brief asks for 3-5 pages, `CASE.md` was about 3,190 words; cut to 2,583 (one diagram, DR-1/DR-2, all required answers and tags kept; evidence lives in TESTING, EXCEPTIONS, the QSA checklist, ADRs). Another iteration is expected to find nothing actionable. Remaining items need the owner: placeholders (account ids, `@your-org` teams, repo names, emails), enabling and observing the workflows on GitHub, QSA review, and anything real-AWS. Earlier rows quote older word counts (2,900 / 3,200): they were true at the time |

## 9. Kind demo + observability (owner-approved autonomous run, 2026-12-20)
Local only (Docker Desktop + kind cluster `zeal-demo`); no real AWS. ADR 0018 (in-cluster git, overlay, app-of-apps), ADR 0019 (observability).
| Step | Outcome | Decisions and why |
|---|---|---|
| 1 Bootstrap + in-cluster git | OK. `local/bootstrap-kind.sh` on a clean cluster: 14 PASS; second run: helm revisions, resourceVersions and policy generations unchanged ("unchanged" for the three charts, git seed "nothing to do"). `make check` exit 0 | Chart archives sha256-verified (cached under `.tools/kind-demo`); git server is `git daemon` over `git://` (not http: no web server or CGI needed for a cluster-internal repository; deviation recorded in ADR 0018), non-root image built locally; kustomize overlay `local/kind/` instead of `sed` on a copy |
| 2 Apps | OK. `examples/apps/checkout` and `shop` (stdlib Python, /healthz, /metrics, JSON logs, non-root uid 10001, read-only root fs): 6 + 3 unit tests; both pods Running through the real Kyverno policies; storefront `/buy` reaches checkout `/pay` through the chart NetworkPolicies. `make check` exit 0 | Image names `kind.local/<team>/<service>:<tag>`; the kind overlay ADDS that prefix to the registry allow-list (ECR rule kept); the tag stays in the committed env values, only repository/replicas/HPA come from `local/kind/values/` |
| 3 App-of-apps + demo flow | OK. `local/demo-flow.sh` 13 PASS (platform change via Git applied by the `platform` Application and reverted; release 1.0.0 to 1.0.1; bad commit `latest` refused by the chart schema (ComparisonError); bad commit with a foreign registry refused by Kyverno admission; `git revert` rollbacks). `check_gitops.py` tests 75 (19 new); `make check` exit 0 except the run before the last Makefile fix, then `make gitops-check` green (see TESTING) | Platform AppProject separate from team projects; root Application has no finalizer; the baseline policies cover every namespace except an exempt list, so `monitoring` was added to that list (and `gitserver` on kind only); dormant prod example (`prod.example.yaml`, `gitops/env/prod`) is never listed in a kustomization (checked) |
| 4 Observability (ADR 0019) | OK on kind. kube-prometheus-stack (Alertmanager and node-exporter off), Loki single binary on a 2 Gi volume, Alloy (API log collection, non-root, read-only root fs) installed by Argo CD from the `platform` project; all Synced/Healthy; Loki returned lines for payments and shop; Grafana admin password generated into a cluster Secret | Argo CD installs the charts (pulls by exact version); sha256 digests recorded in `versions.env` and verified by the bootstrap (Argo CD does not verify them: EXCEPTIONS). Found and fixed on the way: Alloy needs a writable /tmp (emptyDir), and kind's local-path provisioner helper pod (hostPath, root) is correctly refused by the baseline policies, so `local-path-storage` is exempted in the kind overlay only |
| 5 Wiring | OK. Chart: optional `metrics.serviceMonitor` (ServiceMonitor + a NetworkPolicy rule for the monitoring namespace's Prometheus pod only), whitelisted in both team AppProjects, vendored ServiceMonitor schema; monitoring namespace ingress policy; Loki datasource and a 5-panel dashboard provisioned from Git. `check_gitops.py` tests: 81 | The kind values (not the committed env values) switch the ServiceMonitor on, so the non-kind harness and clusters without the operator still render. The Alertmanager datasource is disabled (an Alertmanager that does not exist). The NetworkPolicy assertion has a positive control (a Prometheus-labelled pod is admitted) so a non-enforcing CNI cannot pass it by accident |

## 10. Per-team repo access (owner-approved autonomous run, 2026-12-20)
Goal: a team's apps deploy ONLY from that team's own deploy repository; write access to it is the only way to deploy; only that team writes to it. ADR 0020 (options A monorepo / B repo per team / C repo per service; B chosen). Local only (kind + Gitea); no real AWS, no GitHub. Gitea models the permission semantics; it is NOT GitHub.
| Step | Outcome | Decisions and why |
|---|---|---|
| 1 ADR 0020 | OK. Options scored on the repo's lenses, threat model (who can do what; compromised team member), what stays unproven, what would change the decision | B: the boundary sits where ownership sits (the team), not per service (C: 80 developers, hundreds of repos and credentials) and not per folder (A: GitHub cannot give per-folder write) |
| 2 Gitea in kind | OK. Gitea 28.5.0 rootless (pinned by digest, sqlite on a 1 Gi volume, no ingress, no SSH, sign-in required) replaces `git daemon`; `local/gitea_setup.py` (idempotent, 12 unit tests against an in-memory fake) creates org `zeal`, 4 writer users + 3 read-only Argo CD users with generated passwords and scoped tokens (cluster Secrets only), 3 private repositories, 3 teams each with write on exactly its repository, protected `main` (push list, no force push, no deletion), and the read-only repository Secrets of Argo CD; NetworkPolicy: only Argo CD's repo-server may reach Gitea, Gitea may only resolve DNS. `run-access.sh` section A on a real cluster: 39 checks (permission matrix over real pushes, API 404/403s, protected main, read-only Argo tokens), second configure run `0 change(s)`; Argo CD healthy reading from Gitea over HTTP with the credential Secrets | Own cluster name `zeal-access`; tokens scoped (`write:repository`/`read:repository` + `read:user`), so a team token cannot even list org members; Gitea answers "not found" (404) for a private repository the user cannot see, "not allowed to push"/"protected" where it is visible; the push to `platform-infra` main is allowed only for `platform-user` (`platform-dev-user` is a platform team writer who is not on the push list, to prove the protection and not just the hidden repo) |
| 3 Per-team ApplicationSets + AppProjects | OK on kind. `gitops/platform/applicationsets/teams/{payments,shop}.yaml` replace the shared `non-prod` ApplicationSet (repository, project and namespace are literals; chart from platform-infra, values from the team repository `$values`; hidden folders excluded); AppProject `sourceRepos` is exactly `[own deploy repo, platform-infra]`; kind overlay points the repos at in-cluster Gitea and adds a third source (platform-infra `local/kind/values/<team>/<app>.yaml`, layered after the team's values); values moved to `examples/team-repos/<team>/<service>/values.yaml`; the dormant prod example is `teams/payments-prod.example.yaml` (never in a kustomization). `bump_image_tag.py` and the release workflow template now target `<service>/values.yaml` of the team's own repository (bot token scoped to that one repo, the script read from platform-infra with a separate read-only token). Result on the existing cluster: checkout, storefront and the three observability apps Synced/Healthy from their own repos (56 `run-access.sh` checks); `local/demo-flow.sh` 13 PASS with every push made as the owning user (platform-user for the quota change and the kind-values bad commit, payments-user for the release, `latest` and revert). `make check` exit 0 | Migrating an existing cluster: the old `non-prod` ApplicationSet owns the Applications `payments-checkout` and `shop-storefront`; the new AppSets fail ("already owned by another ApplicationSet") and, because the platform Application prunes last, the sync deadlocks. Delete the old ApplicationSet once (`kubectl -n argocd delete applicationset non-prod`: the Applications carry no finalizer, so the workloads keep running and the new AppSets adopt the names). Found on the way: the retry of a sync that failed on a bad revision keeps its old revisions until its attempts are used up, so a rollback after a refused commit takes up to about 3 minutes longer (the demo-flow timeout is 600 s) |
| 4 `check_gitops.py` rules + tests | OK. New rules: per team exactly one AppProject, one tenant Namespace and one (non-example) ApplicationSet; repository unique per team; AppProject `sourceRepos == [own repo, platform-infra]` (order included); ApplicationSet repository, sources, project and destination are literals (no `{{`), only the keys `goTemplate/goTemplateOptions/generators/template` (no `templatePatch`), one git directories generator `*` + hidden folders excluded, chart from platform-infra with `valueFiles` exactly `$values/{{ .path.path }}/values.yaml` and no inline helm values, Application name `<team>-{{ .path.basename }}`; no team id a dash-prefix of another; no team file mentions another team's deploy repository; `examples/team-repos/<team>/` holds only `<service>/values.yaml` + README + CODEOWNERS template (no hidden/invalid folder names); CODEOWNERS: the per-team `gitops/env` lines are gone and the check now fails if any file under `gitops/` is owned by anyone but platform + security. Tests: `test_check_gitops.py` 112 (was 77 after the layout change; 35 new, each asserting a specific message, with positive controls), `test_argocd_rbac_policy.py` 4, `test_gitea_setup.py` 12, `test_bump_image_tag.py` 7. **Mutation check** (18 deliberate breaks of the new rules in a scratch copy of the script, run through the unchanged suite via `CHECK_GITOPS_PATH`): 18 of 18 caught (each by 1 to 5 tests). `make check` exit 0 | The ApplicationSet rules are deliberately stricter than Argo CD requires (a closed list of keys), because the file is the trust boundary: an open key such as `templatePatch` would let team data reach the repository or the project. Not enforced by the script: that the generated names are free of collisions across teams beyond the dash-prefix rule |
| 5 `run-access.sh`, docs, review | OK. `local/run-access.sh` (own cluster `zeal-access`, `make kind-access`, never in CI) from a clean state: **136 checks passed, 0 failed** (A permissions 39, B deployment from own repo only, C Argo refusals, D offline RBAC with the real argocd CLI, E credentials and NetworkPolicy, F secrets contract, Kyverno admission, self-heal). `local/run-demo.sh` clean: **55 passed, 0 failed**. `make check` exit 0. `run-gitops.sh` retired (its coverage moved to section F). Docs updated: TESTING, gitops/README, EXCEPTIONS, CASE (2,604 words), ADR 0013/0018 notes. `tf-reviewer` on the release template and Gitea scripts: 1 HIGH, 4 MEDIUM; fixed: template header now states one App per team, key in a protected Environment, `main` protected; bump script pinned to a tag (`TOOLS_REF`); `environment:` and `concurrency:` on the bump job; `gitea_setup.py` refuses a non-local `--url` or an unset `KUBECONFIG`. Found by the harness: deleting a folder removes the Application AND its workload (ApplicationSet adds the resources finalizer); documented, not hidden | The GitHub App scoping is a workflow input and not provable on Gitea; the `release.yml` placeholders (`TOOLS_REF`, App ids) are not real. Unproven list: docs/EXCEPTIONS.md |
