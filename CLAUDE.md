# Project: AWS Multi-Account Platform (zeal-task)

Everything for this project lives in this folder. Case brief: `~/Downloads/platform-design-case-candidate (1).pdf`
(summarised in `docs/PLAN.md`). **No Terraform is written until the user approves `docs/PLAN.md`.**

## Requirements (from the user — treat as binding)

1. Secure, scalable AWS foundation: create AWS accounts and place each in an OU **by environment**.
2. Exactly **two OUs**: `prod` and `non-prod` (non-prod holds staging, sandbox, test).
3. Every account is created and configured through a **Terraform module** (no console/click-ops).
4. VPC, IAM access and other AWS services are **reusable modules**, applied to accounts via **GitHub CI/CD**.
5. Validate Terraform locally against an **AWS emulator** (LocalStack or equivalent) before any real AWS use.
6. Draft plan first, code second. Deliverables of the case (design doc, diagram, 2 decision records,
   assumptions/questions) must be derivable from this repo.

## How to decide (mandatory for every non-trivial choice)

Before suggesting or writing code, evaluate against these lenses: **security, governance/compliance (PCI),
resiliency, scalability, cost, operability/developer friction, reversibility**.

- List at least 2–3 real options (including "do less" / the boring option).
- Score them in a table against the lenses above, state the trade-offs in plain words, then **pick one**
  and say what would make you change your mind.
- Record significant choices as an ADR in `docs/adr/` (use `0000-template.md`). Small choices: one line in the PR.
- Don't choose a tool because it is popular. Justify it against this context.
- State assumptions explicitly; ask the user only when the answer changes the design and can't be defaulted.

## Engineering guardrails

- No long-lived AWS keys anywhere. GitHub Actions authenticates via **OIDC** to least-privilege roles;
  separate read-only `plan` role and write `apply` role; `apply` only from `main` behind a protected GitHub Environment
  (prod requires reviewers).
- State: remote, encrypted, versioned, locked; one state per account per layer (small blast radius). Never commit state or `.tfvars` with secrets.
- Pin Terraform and provider versions; commit `.terraform.lock.hcl`.
- Modules: small, single-purpose, versioned, documented inputs/outputs, secure defaults (encryption on, public access off).
- Account resources: `prevent_destroy`, no auto-close on destroy; changes to org/SCP/OU need CODEOWNERS approval.
- Guardrails as code: SCPs, tagging policy, cost/budget alerts, CloudTrail/Config org-wide, policy checks in CI (fmt, validate, tflint, checkov/trivy).
- Honesty about the emulator: it validates plans and resource wiring, **not** IAM/SCP enforcement. Say what was and wasn't proven.
- Never run `terraform apply` against real AWS, or touch real credentials, without explicit user approval.
- **Owner decision 2026-12-19: no real-AWS testing is planned or to be proposed.** Verification is static checks, mocked `terraform test`, the SCP model and emulators (LocalStack/Moto). Any real-AWS access must be asked first and be read-only. `docs/TESTING.md` is the source of truth for what is proven where.

## Layout (planned — see docs/PLAN.md)

```
modules/    reusable, versioned Terraform modules (account, ou, vpc, iam-*, baseline, ...)
live/       per-OU / per-account root configs that call modules
.github/    workflows (plan on PR, apply on merge)
local/      emulator compose file + validation scripts
docs/       PLAN.md, adr/, diagrams
.claude/agents/   project agents
```

## Agents

- `platform-architect` — design + tradeoff analysis; produces ADRs and plan updates. Use before any new component.
- `tf-reviewer` — reviews Terraform/workflows against the guardrails above.
