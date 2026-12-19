# live/_org

Management-account stack: organization, OUs, accounts. Add an account = add one block to `accounts.auto.tfvars` (PR, CODEOWNERS).
Local state in Phase 1; migrate to S3 in the tooling account in Phase 2 (bootstrap runbook).
Run checks: `make check` (static + unit), `make integration` (applies to Moto in a scratch copy).

## Safety notes
- **Never apply to an existing organization without reading the plan** (import first; `aws_service_access_principals` and `enabled_policy_types` are ignored until Phase 3).
- Root emails must belong to `allowed_email_domains` (default `ztask.com`); use monitored shared aliases like `aws+<account>@ztask.com`.
- `environment = "shared"` (org root) is limited to `shared_account_names`; `pci_scope = true` requires `environment = "prod"`.
- Changing an account's `name` or `email` forces replacement, which `prevent_destroy` blocks and which fails the whole plan: handle such changes out of band, then `terraform state` / import.
