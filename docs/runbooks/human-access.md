# Runbook: human access (ADR 0008)

## One-time (console, management account)
1. Enable IAM Identity Center in the home region (eu-central-1). There is no API for the first instance.
2. Apply `live/_org` first (accounts, org features incl. root access management), put the real account ids into `access-accounts.json` (reviewed PR; the stack refuses placeholders), then apply `live/shared/access/identity-center` **by hand in the management account**.
   The first time, nobody has an SSO role yet, so this is done by an admin identity in the management account created for the bootstrap (not the root user for daily work). Configure the S3 backend per `bootstrap.md` BEFORE the first apply: a laptop-local state would diverge and fail on re-apply (duplicate groups).
   Also in the console: require MFA on every sign-in for Identity Center.
3. Add people to groups in the directory (not in Terraform). `break-glass` stays EMPTY.

## Everyday access
Sign in to the access portal, choose account + permission set. Sessions: ReadOnly/SecurityAudit/Billing 4 h, Developer 8 h, admin sets 1 h.

## Prod admin change (break-glass)
1. Open a ticket naming the change and a time window.
2. A second person adds the requester to `break-glass` (directory). Do not use this path until the break-glass alert (Phase 3d) exists.
3. Requester uses `BreakGlass` in the needed account; the SCPs exempt exactly this role (`AWSReservedSSO_BreakGlass_*`) and the pipeline.
4. Remove the membership when done; record the ticket id. (Alerting on every use is Phase 3d.)

## Root
- Member accounts: no root credentials are kept. Privileged root tasks: `sts:AssumeRoot` with a task policy, from a `BreakGlass` session **in the management account** (the group is assigned there). SCPs do not constrain the management account; access to it is the control.
- Management account root: hardware MFA key, stored with the company's physical-key procedure; used only for what cannot be done otherwise.
- UNVERIFIED: `DenyRootUser` (guardrails-core) may also block AssumeRoot task sessions because they run as the account root. Test in a sandbox account before relying on it; if blocked, exempt the specific task actions rather than weakening the deny.

## Leaving Identity Center / changing IdP
Group names and permission sets are the contract. Connect the external IdP, sync the same group names, then remove the directory groups.
