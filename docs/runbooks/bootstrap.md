# Runbook: one-time bootstrap (new organization)

Nothing here is automated on purpose: it runs once, by a human, with an audit trail (ticket id in the PR/commit).
Rehearse on the emulators first: `make integration` (org layer, Moto) and `make integration-state` (state + migration, LocalStack).

Prerequisites: management-account break-glass access with MFA; GitHub repo exists; real GitHub org/repo name decided
(the placeholder `ztask/platform-infra` is refused by the OIDC module unless `allow_placeholder_repo=true`, which must never be set for real AWS).

1. **Org stack (management account, local state).** `cd live/_org && terraform init && terraform apply`. Creates OUs and accounts, including `shared-tooling`.
   Record outputs: `organization_id`, `root_id`, `ou_ids`, `management_account_id`, `accounts`.
2. **Set real ids.** Put the 12-digit account ids in each stack's `ci.json` (workflows refuse the placeholder `000000000000`).
3. **State stack (tooling account, local state).** Assume `OrganizationAccountAccessRole` in `shared-tooling` (time-boxed, logged). In `live/shared/tooling/state` supply `org_id`, `root_id`, `ou_ids`, `management_account_id`, `tooling_account_id`; `terraform apply`.
   Creates `ztask-tfstate-{org,nonprod,prod}-<tooling-id>` and `-replica` buckets in eu-central-1 / eu-west-3.
4. **Migrate state.** Add a `backend "s3"` block (bucket = org zone bucket, key `accounts/<account-id>/<layer>/terraform.tfstate`, `encrypt = true`, `kms_key_id`, `use_lockfile = true`, region `eu-central-1`) to both stacks, then `terraform init -migrate-state`. Verify `plan` is clean, **then** delete local state files.
5. **CI roles.** Apply `modules/iam/github-oidc` in: the management account (`apply_environment = "org"`), the tooling account (`live/shared/tooling/ci-roles`, environment `tooling`, protected state ARNs from step 3), then each workload account (`nonprod` / `prod`). These stacks are `"apply": "manual"`: CI plans them, a human applies them (a pipeline must not edit its own identity).
   Convention: every IaC-created IAM role uses `path = "/workload/"` and the boundary from `tf-apply-boundary`, otherwise the pipeline cannot create or change it. Use the bucket/KMS outputs of the matching zone and `state_key_prefix = accounts/<that account id>/`.
6. **GitHub settings** (checklist below), then open a no-op PR: `plan.yml` must post a summary; merge it: `apply.yml` must report "nothing to apply".

## GitHub settings checklist (verify quarterly; codified in Phase 3)
- Branch protection on `main`: PR required, 1+ approval, Code Owners required, status checks required (`checks`, `plan`), no force-push, no admin bypass, linear history.
- Environments: `org`, `tooling` and `prod` (2 reviewers incl. one security, deployment branches: `main` only, no admin bypass), `nonprod` (no reviewers, deployment branches: `main` only).
- **Blocking:** replace the placeholder teams in `.github/CODEOWNERS` with real GitHub teams; GitHub silently ignores unknown owners, so until then NO review is enforced.
- Actions: allow only actions pinned by SHA; default `GITHUB_TOKEN` read-only; fork PR workflows require approval; no self-hosted runners without review.
- Secrets: none for AWS (OIDC only).

## Per new account (onboarding)
1. PR adds the account to `live/_org/accounts.auto.tfvars` (CODEOWNERS incl. security). Merge -> `org` environment approval -> account exists.
2. **Bootstrap exception** (decision D13/ADR-0004): human assumes `OrganizationAccountAccessRole` once and applies only `modules/iam/github-oidc` for that account. Record ticket id. From then on only CI touches the account.
3. Add the account's `live/<ou>/<name>/<layer>` stacks with `ci.json`.
Automate step 2 (StackSets or a bootstrap pipeline) when onboarding becomes monthly or accounts exceed ~15.
