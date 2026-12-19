# Runbook: bringing an EXISTING AWS Organization under `live/_org`

`live/_org` owns `aws_service_access_principals` and `enabled_policy_types`. Applying it to an organization that has other
services or policy types enabled **disables them** (disabling a service access principal turns that service off org-wide).

1. Read the current state (management account, read-only credentials):
   `aws organizations describe-organization` and `aws organizations list-aws-service-access-for-organization`.
2. Set `service_access_principals` and `enabled_policy_types` (tfvars) to a **superset** of what step 1 shows.
3. `terraform import aws_organizations_organization.this <org-id>` (and import existing OUs/accounts: see bootstrap.md).
4. `terraform plan`. **Required: zero removals** from the principals list and from policy types, and no replacement of any account.
   Anything else: stop and review with the platform and security owners.
5. Apply only through the `org` environment gate. Never with `-target`.
6. Confirm per region that the delegated admin exists: `aws guardduty list-organization-admin-accounts --region <r>` and
   `aws securityhub list-organization-admin-accounts --region <r>` for eu-central-1 and eu-west-3.

Known gap: no CI check yet fails a plan that removes a principal. Until added, step 4 is a manual gate (tracked in docs/EXCEPTIONS.md section 6).
