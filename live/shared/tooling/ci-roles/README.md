# live/shared/tooling/ci-roles

CI identity (OIDC provider, tf-plan, tf-apply, boundary) for the shared-tooling account. Applied by a human (`"apply": "manual"`):
a pipeline must not be able to edit its own identity. Inputs: outputs of `../state`. Same pattern for the management account
(`apply_environment = "org"`) and for each workload account (`nonprod` / `prod`).
