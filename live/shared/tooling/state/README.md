# live/shared/tooling/state

Creates the three state buckets (org, nonprod, prod) with KMS keys and replication to eu-west-3, in the shared-tooling account.
Inputs come from `live/_org` outputs. Bootstrap order and the state migration are in `docs/runbooks/bootstrap.md`.
