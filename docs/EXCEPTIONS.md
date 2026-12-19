# Exceptions, switches, accepted risks and placeholders

Everything here is a place where the code deliberately differs from "strict and complete". Each item has a reason and where it is checked. Read with `docs/TESTING.md` (what is proven where).

## 1. Policy-scan (checkov) skips

The gate reports 552 passed, 0 failed, 55 skipped. Every skip is an inline `#checkov:skip=ID:reason` next to the resource; none is a blanket ignore.

| Where | Checks skipped | Why |
|---|---|---|
| `modules/iam/github-oidc` (permissions boundary) | CKV_AWS_286/287/288/289/290/355, CKV_AWS_62/63, CKV2_AWS_40 | The boundary is an allow-all ceiling by design; effective access is the intersection with the role policy, and tamper paths are explicitly denied |
| KMS key policies (`audit/log-archive` primary and replica, `monitoring/security-alerts`) | CKV_AWS_109, CKV_AWS_111, CKV_AWS_356 | In a key policy `Resource "*"` means "this key"; account-root `kms:*` is the standard way to keep a key administrable; there is no wildcard principal |
| Access-log buckets (`state/backend`, `audit/log-archive`: 2 each) | CKV_AWS_18, CKV_AWS_144, CKV_AWS_145, CKV2_AWS_62 | They are the log target (logging them recurses), S3 log delivery supports only SSE-S3 and non-Object-Lock targets, logs are re-creatable, nothing consumes events from them |
| `audit/log-archive` replica bucket | CKV_AWS_144 | It is the replica; replicating the replica adds nothing |
| `audit/org-trail` | CKV_AWS_252, CKV_AWS_67, CKV2_AWS_10 | Alerting uses EventBridge rules (ADR 0010), not an SNS topic or CloudWatch Logs copy per trail; the multi-region check misreads organization trails |
| `modules/network/tgw` | CKV_AWS_331 | Shared attachments are auto-accepted, but only principals of our organization can attach (RAM share with `allow_external_principals=false`); attaching is also pipeline-only by SCP |
| `github/repo-settings` | CKV_GIT_3 | Vulnerability alerts are enabled through their own resource; the inline argument is deprecated |

Earlier skips that were **removed** by the pipeline-hardening phase: the state buckets' CKV_AWS_18 and CKV2_AWS_62 (now have logging and notifications), and the deferred archive skips (replication and logging were built).

## 2. Emulator-only switches

Each switch **defaults to the real/secure behaviour** and exists only because an emulator lacks an API. Setting one to the emulator value is flagged by a `check` block (a plan warning) in the stack, and only the harness in the last column sets it.

| Switch (where) | Default | Turned off in | Because |
|---|---|---|---|
| `enable_ram_org_sharing` (`live/_org`) | true | `run-org.sh` | Moto lacks the RAM service-linked role |
| `root_access_management_enabled` (`live/_org`) | true | `run-org.sh` | Moto has no root-credentials API; has `prevent_destroy` and an `iam.amazonaws.com` precondition when on |
| `finops_ce_enabled`, `finops_budgets_enabled` (`live/_org/finops.tf`) | true | `run-org.sh` | Moto: Cost Explorer returns 500, Budgets has no `ListTagsForResource` (apply hangs) |
| `delegate_securityhub`, `org_delegated_principals` (`live/_org`) | on / full list | `run-org.sh` (narrowed) | Moto rejects some delegated-admin principals |
| `access_analyzer_enabled`, `securityhub_enabled`, `guardduty_organization_enabled`, `config_aggregator_enabled` (`live/shared/security/audit`) | true | `run-audit.sh` | Moto lacks org Access Analyzer, Security Hub configuration, GuardDuty org configuration, Config aggregator role policy |
| `access_logging_enabled` (`live/shared/log-archive/archive`) | true | `run-audit.sh` | Moto rejects `PutBucketLogging` to a bucket-owner-enforced target; logging is read back on LocalStack |
| `ram_share_enabled` (`live/shared/network/tgw`) | true | `run-network.sh` | LocalStack free tier has no RAM and Moto cannot read shares |
| `allow_placeholder_repo` (`live/shared/tooling/ci-roles`, `modules/iam/github-oidc`) | false | emulator and mocked tests | The repo `ztask/platform-infra` is a local-only placeholder; the module refuses it for real use |
| `allow_placeholder_account_ids` (`live/shared/access/identity-center`) | false | mocked tests | Refuses to apply with the committed `0000000000NN` account ids |

Not switchable, simply unsupported on any emulator we have: Identity Center provisioning, Object Lock enforcement, KMS use, SCP enforcement (see `docs/spike/SUMMARY.md`).

## 3. SCP exemptions (who is allowed through the guardrails)

SCPs deny; these are the carve-outs. Policy source: `modules/org/scp-catalog`. Rollout stage default: `guardrails-core`, `region-restriction`, `security-floor` = `canary` (sandbox account only); `prod-hardening`, `nonprod-cost`, `pci-cde` = `off`. **Nothing is enforced org-wide yet**, and none of it is tested against real AWS.

| Exemption | Applies to | Reason | Protection of the exemption itself |
|---|---|---|---|
| Break-glass: `AWSReservedSSO_BreakGlass_*` (two path forms), `OrganizationAccountAccessRole` | Most denies | Emergency and bootstrap access | `ProtectBreakGlassIdentity` denies creating or editing those roles to everyone except the bootstrap role; the `break-glass` group has no standing members and must not be populated until alerting is verified |
| Pipeline role `tf-apply` | Trail updates, TGW creation and attachment, account protections | The pipeline maintains the audit trail, TGW attachments and its own roles | Role and boundary protected by `ProtectCiIdentity`; apply only from `main` behind a protected environment |
| `tf-apply` in the security account | Region restriction | Maintains the us-east-1 alert rules (EventBridge/SNS/KMS are not global services); `region_exempt_principal_arns` accepts exact role ARNs only | Validation rejects wildcards |
| Global-service action list | Region restriction | IAM, Organizations, SSO, budgets, CE, etc. have no region | List is explicit |
| `s3:BypassGovernanceRetention` | Break-glass only (not even the pipeline) | Object Lock governance mode is only as strong as who may bypass it | |
| `pci-cde` loosened | PCI account | Uniform networking (ADR 0009) needs an internet gateway and TGW attachment in every VPC, so those two denials were removed; peering/VPN/Direct Connect and public IP at launch remain denied. **Needs a QSA review before use** | Stage `off`; TGW attachment remains pipeline-only |
| `sts:AssumeRoot` | Break-glass and pipeline | Root sessions can bypass resource policies | SCPs never apply to the management account, so the real control is who can sign in there (only BreakGlass and Billing); SCP is defence in depth |
| `DenyRootUser` vs root sessions | | | **Unverified** whether it also blocks `AssumeRoot` task sessions |

## 4. Accepted risks and known deviations

| Item | Decision / consequence |
|---|---|
| Audit archive uses Object Lock **GOVERNANCE** (395 days), not COMPLIANCE | The pipeline may maintain bucket and key policies, so the archive is tamper-resistant, not tamper-proof; bypass of the lock is break-glass only by SCP. COMPLIANCE or a separate backup account is the stronger option (ADR 0007, ADR 0011) |
| Network: one prod and one non-prod TGW route table | Prod and non-prod cannot route to each other; the three non-prod VPCs (staging, test, sandbox) can still reach each other. Data-tier NACLs deny other VPCs as a second layer. **No baseline for workload security groups** (default SG is emptied) |
| Uniform, expensive network in every environment | 3 NAT gateways and 6 interface endpoints in every VPC (about USD 1,200 per month idle, an unverified estimate). Chosen by the owner; sandbox/test could drop endpoints (`interface_endpoints = []`) |
| GitHub environments accept one approver from the list | ADR 0004's "two reviewers" is not enforced; GitHub offers no required count |
| `live/shared/github` is excluded from CI (`"ci": "skip"`) | It needs GitHub credentials, not an AWS role; the exclusion is allow-listed in `scripts/detect_stacks.py` and refused for any stack using the AWS provider; applied manually, so UI drift is **not** monitored |
| Many stacks are manual-apply (`"apply": "manual"`) | `_org/alerts`, `shared/access/identity-center`, `shared/log-archive/archive`, `shared/network/tgw`, `shared/security/alerts`, `shared/security/audit`, `shared/tooling/ci-roles`, `shared/tooling/state`: they change foundations or run in accounts the pipeline role cannot manage. CI only plans them |
| AWS workflows are dormant | `plan.yml`, `apply.yml` and `drift.yml` only run when the repository variable `AWS_ENABLED` is `'true'` (unset). Their code is still linted by `actionlint` and `zizmor`. Enabling them requires replacing every placeholder in section 5 first (the placeholder guard in `scripts/detect_stacks.py` still refuses `000000000000`) and creating real `tf-plan`/`tf-apply` roles |
| No automated dependency updates | Dependabot was tried and removed: its per-ecosystem runs cluttered the Actions tab, and its first PR (`setuptools<85`) would have broken the SCP lint. Every pin (actions by SHA, tools in `.github/ci/requirements.txt`, Terraform/tflint/actionlint/gitleaks/terraform-docs versions in `ci.yml`, provider versions in the lock files, the Moto digest) is updated by hand. `setuptools` must stay below 81 (parliament needs `pkg_resources`). `scripts/check_lock_platforms.py` fails CI when a lock file has fewer than two h1 hashes |
| Live stacks have no backend block | Added at bootstrap per `docs/runbooks/bootstrap.md` (the state bucket does not exist before it is created) |
| Alerts only exist in the security account and (new) the management account | Member accounts have no alert stack; many detections are missing (see ADR 0010). Alarm destinations (`alarm_actions`) default to empty and only warn |
| Replication copies new objects only | S3 Batch Replication for existing objects is not built; replication of delete markers is off |
| Object Lock is set when the buckets are created | If a bucket ever existed without it, Terraform would plan a replacement and `prevent_destroy` would block it. Whether AWS allows enabling Object Lock on an existing bucket was not verified. No real bucket exists, so this is greenfield |

## 5. Placeholders that must be replaced before any real use

| Placeholder | Where |
|---|---|
| GitHub org/repo `ztask/platform-infra` | `live/shared/tooling/ci-roles`, `docs`, module defaults (refused by the module for real use) |
| Account ids `000000000000`/`0000000000NN` | every `ci.json`, `access-accounts.json`, `network/shared-outputs.json` (organization ARN, bucket ARN, TGW id, central bus ARN, `tgw_attachments`) |
| Root emails `aws+<name>@ztask.com`, `finops@ztask.com`, alert emails | `live/_org/accounts.auto.tfvars`, finops, alerts stacks; `ztask.com` must receive mail |
| `@your-org/...` teams | `.github/CODEOWNERS` (until real, CODEOWNERS review is not enforceable) |
| Budget amounts | `budgets_usd` in `live/_org/accounts.auto.tfvars` |
| `network/cidr-registry.json` ranges | Reviewed source of truth; add a VPC here before creating it |

## 6. Open gaps (not built)

Alerts in member accounts; the missing detections listed in ADR 0010 (Identity Center membership changes, root sessions, tampering with the alert rules, `OrganizationAccountAccessRole` use); central bus restriction to the forwarder role name and dead-letter queues; Security Hub Central Configuration (PCI standard only covers the security account); a CI guard against removing organization service principals; workload security-group baseline; request/approve tool for prod access; the developer-facing team layer and the whole GitOps part (design only, `docs/CASE.md`).

## 7. No branch protection on the live repository

The GitHub repository has **no ruleset and no branch protection**: the owner pushes straight to `main` (decision 2026-12-20). `ci.yml` runs seven jobs on every push and pull request, but nothing makes a merge wait for them, a failing push still lands, and anyone with write access can force-push or delete `main`. That is acceptable for a single-owner repository; it would not be for a team.

What exists as code but is **not applied** to this repository: `modules/github/repo-settings` and `live/shared/github` describe the intended protection (a ruleset on the default branch with no bypass actors, protected Environments for `apply`). That stack is excluded from CI (`"ci": "skip"`) and has never been applied (needs GitHub credentials).

To add protection later: Settings > Rules > Rulesets > New branch ruleset, target the default branch, require a pull request and the seven check names (`Format, lint, security`, `Validate`, `Unit tests`, `Emulator: organization`, `Emulator: audit`, `Emulator: alerts`, `Secret scan`), block force pushes and deletions. The names must match the job names in `.github/workflows/ci.yml`. For a public repository also enable secret scanning and push protection, and require approval for workflows from outside collaborators.
