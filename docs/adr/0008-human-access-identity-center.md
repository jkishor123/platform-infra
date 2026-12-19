# ADR 0008: Human access through IAM Identity Center, break-glass, and no member-account root credentials

- Status: accepted (plan defaults approved 2026-12-19: built-in directory, groups platform-admins / developers / security / finance / auditors)

## Options considered
| Option | Security | Governance | Operability | Cost | Reversibility |
|---|---|---|---|---|---|
| A. IAM Identity Center, groups -> permission sets -> accounts, all as code | Short-lived credentials, MFA, one place to revoke; SCP already denies IAM users | Assignments are reviewed PRs | One portal for all accounts | Free | High |
| B. IAM users per account | Long-lived keys; the SCP forbids them | Drift per account | N x accounts to manage | Free | Medium |
| C. Per-account SAML roles to an external IdP | Good | Per-account trust to maintain | Heavy | IdP cost | Medium |
| D. Humans assume `OrganizationAccountAccessRole` | Full admin everywhere | No separation | Quick | Free | n/a |

**Chosen: A.** The directory is the Identity Center built-in one for now; swapping to an external IdP later changes only where group membership comes from, not the permission sets or assignments.

## Permission sets (all in code, `modules/access/identity-center`)
| Set | Policy | Session | Where |
|---|---|---|---|
| ReadOnly | ReadOnlyAccess + deny of secret/data reads | 4 h | everyone who needs to look; the default for prod |
| Developer | PowerUserAccess + deny of IAM users/keys, organization/account changes, and tampering with audit services | 8 h | non-prod accounts only |
| PlatformAdmin | AdministratorAccess | 1 h | non-prod accounts only. Shared accounts (state, CI roles, TGW, audit evidence) are guarded like prod: break-glass only |
| SecurityAudit | SecurityAudit + ViewOnlyAccess | 4 h | all accounts |
| Billing | Billing job function | 4 h | management account only |
| BreakGlass | AdministratorAccess | 1 h | every account **including the management account**, assigned to the `break-glass` group, which has **no standing members** |

Guard in the module (an allowlist, not a flag): in prod accounts a group may hold only `prod_allowed_permission_sets` (default ReadOnly, SecurityAudit); anything else needs a group in `prod_admin_groups` (default `break-glass`). Developer and PlatformAdmin to prod fail at plan time. `prod_account_ids` is required and non-empty, so the guard cannot be switched off by an empty list; the stack passes prod plus shared accounts and refuses placeholder ids.

## Elevated prod access
Break-glass plus ticket-driven assignment now (add a user to `break-glass` or a short-lived assignment in a reviewed PR; remove it afterwards). Every use must alert (Phase 3d). A request/approve tool (e.g. AWS TEAM) is a later candidate. Cost of this choice: a human in the loop for every prod change; benefit: no standing prod admin.

The SCPs exempt `AWSReservedSSO_BreakGlass_*` (so the permission set must keep that exact name), `OrganizationAccountAccessRole` and the pipeline role. Because an exemption is only as strong as the identities it names, `guardrails-core` also denies everyone except `OrganizationAccountAccessRole` from creating or editing those roles (`ProtectBreakGlassIdentity`). Review found that without it any admin could rewrite the bootstrap role and escape every deny.

## Root users
Member-account root credentials are removed with **centralized root access management** (`aws_iam_organizations_features`: RootCredentialsManagement + RootSessions; `prevent_destroy`, and a precondition that `iam.amazonaws.com` trusted access stays on), so there is no root password or MFA to guard in each account. Privileged root tasks are done with short-lived `sts:AssumeRoot` sessions.
**What actually controls AssumeRoot:** it is called from the **management account** (or a delegated admin) and targets a member account. SCPs never apply to the management account, so `DenyAssumeRootExceptBreakGlass` is defence in depth for delegated accounts only. The real control is who can sign in to the management account: only `BreakGlass` (admin) and `Billing`, plus the management root user. Narrowing further (IAM conditions on `sts:TargetMemberAccount` / `sts:TaskPolicyArn`) is a follow-up. `guardrails-core` also denies the root user everything.
**Unverified:** whether `DenyRootUser` also blocks root task sessions (they run as the account root). Test in a sandbox before relying on root recovery; if blocked, exempt the specific task policy, not the whole root deny.

## Verification status
| Claim | Evidence |
|---|---|
| Module guards (prod allowlist, empty prod list, unknown refs, session limits, name/arn rules), assignment matrix, no standing prod/shared admin | `terraform test` with mock provider (15 module + 5 stack tests, guard mutation-checked) |
| SCP statements (exempt identities protected, AssumeRoot, TGW attach) | our Python model of SCP evaluation and catalog tests. **Not AWS.** |
| Identity Center provisioning, `aws_iam_organizations_features`, SSO role name/path, AssumeRoot vs DenyRootUser, **MFA** | **nothing.** Moto lacks `sso-admin ListTagsForResource` (the provider hangs retrying) and the root-credentials API; LocalStack free has no SSO |
MFA is an Identity Center setting changed in the console (Terraform does not manage it): enforce "every sign-in" with MFA there. Alerting on break-glass use and on membership changes is Phase 3d; **do not populate `break-glass` before it exists.**

## Not covered / consequences
The Identity Center instance is enabled once by hand in the console (there is no API to create the first instance); group membership is managed in the directory, not here. Sign-in, MFA and session behaviour cannot be tested locally. Delegating Identity Center administration to `shared-security` is a possible later step.
