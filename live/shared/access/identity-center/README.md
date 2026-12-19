# live/shared/access/identity-center

Human access (ADR 0008): groups, permission sets and group-to-account assignments in IAM Identity Center. Runs in the **management account**
(Identity Center lives there), applied by a human (`"apply": "manual"`).

Prerequisite: enable Identity Center once in the console. Account ids come from `access-accounts.json` (placeholders until `live/_org` is applied).
Prod admin access: only the `break-glass` group (module guard). To give someone prod admin for a change window, add them to `break-glass`
(or add a time-boxed assignment in a reviewed PR) and remove it afterwards.

## Verification status
Proven: module and stack guards by mocked `terraform test`. NOT proven anywhere (no emulator supports it): Identity Center provisioning, MFA, SSO role names, root sessions. See ADR 0008.
Apply identity: an admin in the management account (bootstrap), with the S3 backend configured first. `ci.json` makes CI plan only.
