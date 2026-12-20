# ADR 0014: Team-stack policy: a source-allowlist script

- Status: accepted (owner decision, 2026-12-20; design details by the platform builder, checkpoint 1)
- Date: 2026-12-20

## Context
Teams edit Terraform in `live/<env>/<account>/<team>/<stack>/` (ADR 0012) and the pipeline applies it. If a team can write a `resource`, `provider` or
`local-exec` it can create anything the apply role allows (IAM users are denied by SCP, but roles, security groups, public endpoints and cross-account
access are not), so "teams only use catalog modules" must be enforced by a check, not by convention. The rule of the case: the platform reviews *shape and
risk*, not every change; a change that only instantiates a catalog module in the team's own path with in-policy inputs merges on the team's review plus automated checks.

## Options considered
| Option | Security | Governance / PCI | Resiliency | Scalability | Cost | Dev friction | Reversibility |
|---|---|---|---|---|---|---|---|
| A. Source-allowlist script over the HCL files (`scripts/check_team_stacks.py`) | Blocks the whole class "team wrote a resource" before any plan; cannot see what a module creates | Rules are readable code with tests; one negative control per rule | Runs offline, no credentials, no plan | Linear in files; one file to extend | Python standard library only, runs in `make check` and CI lint | Instant, local error messages | High |
| B. OPA/Conftest on the plan JSON (or on HCL) | Sees the real resources and attribute values (strongest) | Rego is auditable and widely used | Needs a plan (read credentials, network, git access to modules) so it only runs where plans run, which is dormant | Good | A new tool and language to pin, learn and keep | Rego errors are harder to read; needs a plan to see them | Medium |
| C. checkov custom policies | Good for attributes of resources that exist; poor at "this block type must not exist" | Reuses a tool already in the gate | Offline | Fair | No new tool | YAML/Python policy API quirks | High |
| D. Do less: CODEOWNERS review only | A tired reviewer is the only control | Weak evidence for an assessor | n/a | The platform reads every PR (the 5-day ticket queue returns) | Free | Slow | High |

## Decision
**A**, as the owner decided. It is the cheapest control that makes the central promise true today, offline, with the tools the gate already runs. B is stronger
at the resource level and is the planned addition **when the plan workflow is live** (revisit trigger); A and B are not alternatives forever, A is the layer that
needs no plan.

**Limit, stated plainly: the script inspects code, not plans.** It does not evaluate expressions, so it cannot know what a catalog module will create for a given
input; it relies on the catalog modules being safe by construction (tests, validations, review of `modules/`), on the plan role being read-only, and on SCPs as the outer fence.

### Rules (each has a failing test)
In a team stack only these top-level blocks are allowed: `module`, `variable`, `output`, `locals`, plus the verified `_platform.tf`.
Rejected: `resource`, `data`, `provider`, `terraform`, `import`, `moved`, `removed`, `check`, provisioners and `connection`, `local-exec`/`remote-exec`, `terraform_data`,
`null_resource`, local-file functions (`file()`, `templatefile()` ...), the `providers` argument on a module, relative/foreign/registry module sources, branch refs, commit SHAs,
refs without semver, a tag that does not belong to the module it is attached to, a module outside the team catalog (`CATALOG` constant: today `storage/s3-bucket`, `messaging/sqs-queue`, `database/rds-postgres`, `iam/service-role`; `eks/cluster` is deliberately absent, ADR 0015),
override files (`override.tf`, `*_override.tf`), `.tf.json`, tfvars and test files, sub-directories. Layout: team folders only at `live/<env>/<account>/<team>/<stack>`; only the platform layers
`network` and `baseline` may sit directly under an account; reserved team names (platform layers, account names, AWS prefixes) and malformed names are rejected.
A module's `team`, `owner` and `environment` arguments, if present, must be string literals equal to the folder name, the platform owner and the account's environment.
CODEOWNERS must give each team path to the team alone, while `ci.json` and `_platform.tf` stay with platform and security (CODEOWNERS is last-match-wins; the script evaluates it that way and fails when a team rule is placed after the `ci.json` rule).

### Design problem: a stack needs a provider and `default_tags`, but teams may not write providers
Owner/team tags are enforced through `default_tags` (`docs/CASE.md`), and Terraform needs one `provider "aws"` block per stack. Options:
| Option | Verdict |
|---|---|
| 1. **Platform-owned `_platform.tf` in each team stack**, CODEOWNERS = platform + security, content verified against `scripts/templates/team-platform.tf.tmpl` with only `region`, `team`, `owner` substituted (region must equal `ci.json`, team must equal the folder, owner must equal the module `owner` literals) | **Chosen.** Works with plain `terraform validate/plan` locally and in CI, reviewers see exactly what runs, teams cannot add `assume_role`, aliases or endpoints, and a hand edit is a failing check and a platform-owned file diff |
| 2. CI generates the provider at plan time | Strongest against edits, but local `terraform validate` and the Moto harness would not see what CI runs; invisible to the reviewer |
| 3. Let teams write `provider "aws"` and parse it for "only region and default_tags" | A hand-rolled HCL policy parser for an attack surface that includes `assume_role`, `endpoints`, `profile`; every new provider argument is a hole |
| 4. A provider block inside every catalog module | Breaks module composition (aliases, `for_each`), duplicates tags, and one provider per module instance |
`terraform fmt`-style drift is avoided because the template is the single source: a template change is a platform-owned PR that also rewrites each `_platform.tf` (the check fails until it does).

### Tags
Module resources carry `team`, `service`, `env`, `owner`, `managed-by` explicitly (visible in module tests). `_platform.tf` sets `team`, `owner`, `managed-by` as provider `default_tags` as a backstop for any resource a module forgets to tag. Same values, so no perpetual diff.

## Consequences
- A team cannot create anything the catalog does not offer: new needs are a request for a module (ADR 0012 release flow), which is the intent and also the cost: the catalog must keep up (migration order in `CASE.md`).
- Adding a catalog module is two reviewed changes: the module (`modules/**`) and a `CATALOG` entry in the script (`/scripts/` is platform + security).
- The 4 example stacks have a `#checkov:skip=CKV_TF_1` (tag instead of commit hash); a team copying an example inherits it. Tag immutability is not enforced yet (checkpoint 2).
- `terraform init` of a team stack needs to reach GitHub for the tagged module. `make validate` does **not** init team stacks (no tag exists, CI has no network path to one); `local/run-teams.sh` applies them to Moto with sources rewritten to local paths. Fetching by tag is **not proven** until checkpoint 2.
- The parser is a small tokenizer for block structure, not a full HCL parser. Anything it cannot read fails closed ("cannot parse"). Odd-but-valid HCL may be refused; that is acceptable for team stacks.

## Revisit when
The plan workflow is live (add Conftest on the plan JSON for resource-level rules: allowed resource types, no public ACL, no wildcard principals); a team needs a construct the allowlist cannot express (extend the catalog, not the allowlist); a bypass is found (add its negative test first).

## Addendum (checkpoint 2, 2026-12-20): catalog entries and the IAM rules
`CATALOG` now also holds `database/rds-postgres` and `iam/service-role`; `eks/cluster` is platform-provided and not callable by teams (ADR 0015, ADR 0016). New rules, each with a failing test: an IAM catalog module block must be in `iam.tf` (platform + security own it via CODEOWNERS, `iam.tf` may hold only IAM modules), `permissions_boundary_arn` must be the literal `arn:aws:iam::<ci.json account_id>:policy/tf-apply-boundary`, `path_root` may not be set. The checker stays fail-closed: it also rejects comments inside `${ }` (a quote in a comment could desync the tokenizer from Terraform and hide a block) and any committed sub-directory, including a hidden `.terraform/` (it could carry module code that `init` reuses). The script is mutation-tested (the checkpoint-2 additions: 9 deliberate breaks, all caught). Limits unchanged: it reads code, not plans.
