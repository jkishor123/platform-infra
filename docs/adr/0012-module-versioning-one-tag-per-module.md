# ADR 0012: Module versioning: one git tag per catalog module

- Status: accepted (owner decision, 2026-12-20; details proposed by the platform builder, checkpoint 1)
- Date: 2026-12-20

## Context
The case (`docs/CASE.md`) has 80 developers in 12 teams instantiating platform modules from their own paths in this repository. A team must be able to
stay on a module version it has tested, upgrade when it chooses, and never be changed by someone else's merge. Today every stack calls modules by a
relative path (`../../modules/...`), so a change to a module changes every consumer in the same pull request. That is right for the platform's own
foundation stacks (one reviewer group, changed together) and wrong for 12 teams with different release cadences and PCI scope.
Constraints: one monorepo (decided), no Dependabot (EXCEPTIONS.md), no real AWS and no network from `make check`, Terraform `>= 1.9`.

## Options considered
| Option | Security | Governance / PCI | Resiliency | Scalability | Cost | Dev friction | Reversibility |
|---|---|---|---|---|---|---|---|
| A. One git tag per module (`<area>-<name>-v<semver>`) | A fix ships and is adopted per module; a bad release hurts only teams that bumped | Each version is a reviewable, immutable artefact (once tags are protected); upgrade is a one-line PR per team | Teams are insulated from other modules' churn | 20 modules release independently | A release workflow (built in checkpoint 2) | Low: bump a ref; semver tells how risky | High: switch to B or C by changing sources |
| B. One repo-wide version (`v1.4.0` for everything) | A security fix to one module forces a version of all | Coarse: a major bump for `eks` drags `s3-bucket` consumers into an upgrade | One breaking module blocks all upgrades | Poor with many modules | Cheapest release process | Upgrades are big-bang | High |
| C. Private registry (Terraform Cloud, Artifactory, S3 + registry protocol) | Same as A, plus a signed/immutable store | Best audit trail | Another service on the critical path of every `init` | Good | Licence or hosting plus operating it | Extra login/credentials for teams and CI | Medium |
| D. Do less: relative paths and branch refs (`?ref=main`) | Worst: any merge to `main` changes every team's next plan | Nothing pins what was reviewed | A module bug is everyone's incident | Does not scale past one team | Free | None until it breaks | High |

## Decision
**A: one git tag per module.** Reasons: it is the only option that gives teams independent upgrades without new infrastructure; B couples unrelated
modules; C is the stronger long-term answer but adds a service and credentials before there is a single consumer; D is what the case calls the problem.

### Tag name
`<area>-<name>-v<MAJOR>.<MINOR>.<PATCH>`, where `<area>/<name>` is the module's folder under `modules/` (lower case, digits, hyphens), for example
`storage-s3-bucket-v1.0.0` for `modules/storage/s3-bucket`. No pre-release or build suffix on a tag a team may use. The pair `<area>-<name>` must be unique
across the catalog (the release workflow refuses a module whose joined name collides with another). Tags are never moved or deleted; a bad release is
fixed by a new patch version and, if needed, a deprecation note in the module's `CHANGELOG.md`.

### Source form in a team stack (exact)
```hcl
module "bucket" {
  source = "git::https://github.com/jkishor123/platform-infra.git//modules/storage/s3-bucket?ref=storage-s3-bucket-v1.0.0"
  ...
}
```
`scripts/check_team_stacks.py` (ADR 0014) accepts only this shape: the repository URL, a `//modules/<area>/<name>` subdirectory that exists and is in the
team catalog, and a `?ref=` equal to `<area>-<name>-v<semver>` of the same module. Branch refs, commit SHAs, missing refs, other repositories, registries and
relative paths are rejected in team paths. (`jkishor123/platform-infra` is the repository URL in use; it changes in one constant if the repository moves.)

### What is a breaking change (major)
- Removing or renaming an input or output, changing a type, or adding a **required** input.
- A default that changes what an existing configuration gets: a plan of the previous example stack shows a **replace or destroy** (names, encryption mode, key, subnets), or changes where connection details are published.
- Tightening a validation so that a value that was valid becomes invalid.
- Changing the SSM parameter names under `/<team>/<service>/<env>/<name>/<attribute>`, or dropping a published attribute (consumers read these).
- Moving a resource address without a `moved` block; raising the required Terraform or provider **major** version.
### Minor / patch
- **Minor:** a new optional input with a behaviour-preserving default, a new output, a new optional resource that is off by default, loosening a validation, a security hardening whose plan diff is in-place only (note it in the changelog).
- **Patch:** a fix or documentation change with **no plan diff** for existing configurations.
Rule of thumb for the reviewer: run the previous release's example stack against the new code; no diff = patch, in-place diff = minor, replace/destroy or interface change = major.

### Platform-internal stacks
Stacks owned by the platform (`live/_org`, `live/shared/**`, per-account `network` and `baseline`) keep **relative** sources. They change together with their
modules in one reviewed PR and `scripts/detect_stacks.py` selects them through the relative path. Team stacks reference tags, so a module change on a branch
**does not** select team stacks for planning; only a change in the stack (a version bump) does. That is the intended isolation.

### Catalog contract (every team-facing module)
Required inputs `team`, `service`, `environment`, `owner`; tags `team`, `service`, `env`, `owner`, `managed-by` that callers cannot override; encryption on,
public access off, validations on names; no Allow statements for consumers (identity policies are the consumer's). Connection details (names, ARNs, URLs;
**never secrets**) are published to SSM Parameter Store at **`/<team>/<service>/<env>/<name>/<attribute>`** (`name` = the resource, for example `uploads/bucket_arn`,
`orders/queue_url`); modules with secrets use Secrets Manager under the same prefix. The GitOps charts read the same paths (`docs/CASE.md`).

### Built in checkpoint 2 (2026-12-20)
- **Release workflow** `.github/workflows/release-module.yml` (manual `workflow_dispatch`, inputs `module` and `version`, passed to shell steps through `env` only). It refuses a run not started from `main`; runs `scripts/release_module.py check` (module path exactly `modules/<area>/<name>`, plain semver without `v` or pre-release, joined name `<area>-<name>` unique across modules, tag not existing, version greater than the module's latest tag, a `## [X.Y.Z] - date` entry in the module's `CHANGELOG.md`); runs the team-stack checker, the changelog check and that module's mocked tests; then creates the tag through the GitHub API on the run's commit. Permissions: none at workflow level, `contents: write` on the one job. No AWS, no OIDC, SHA-pinned actions, `actionlint` and `zizmor` clean. **The workflow itself has never run on GitHub.**
- **Changelog convention:** `modules/<area>/<name>/CHANGELOG.md`, Keep-a-Changelog style, required for every team-catalog module and for `eks/cluster`; `release_module.py changelogs` (in `make scripts-test`) also fails when a team stack pins a tag whose version has no entry.
- **Offline tag-resolution harness** `local/run-tags.sh` (Moto, also a CI job): builds a scratch git repository with the modules, tags a module through the same release rules, rewrites a copy of a real team stack to `git::file://<scratch>//modules/storage/s3-bucket?ref=<tag>`, and shows `terraform init` fetches exactly the tagged content (byte-equal to `git show <tag>:...`), not the newer HEAD, fails for a missing tag, and the stack plans against Moto. **It uses `file://`, not `https://github.com`**: authentication, rate limits, redirects and TLS to GitHub are not exercised.
- **Still not built:** tag protection (needs a repository ruleset the owner has chosen not to have, EXCEPTIONS.md section 7), signing or attestation of releases, a "support window" report of stacks on old versions.

## Consequences
- Upgrades are explicit PRs per team and stack; nothing moves a team's plan without a change in its path. A team that never bumps stays on an old, possibly vulnerable version: the platform needs a way to find them (a search for old refs; a report is part of the adoption metrics) and a stated support window (proposal: the current and previous major, previous major for 90 days after a new one).
- `terraform init` in a team stack needs network access to GitHub; CI for team stacks needs a read token or a public repository. Not solved here.
- checkov flags tag refs (`CKV_TF_1` wants a commit hash). We skip it inline in the team stacks (EXCEPTIONS.md): the policy script, not checkov, controls sources, and immutable tags depend on the ruleset above.
- Many small tags; the release workflow, not people, creates them.

## Revisit when
More than about 25 modules or 30 teams (consider a registry, option C); a tag is ever moved or a release has to be pulled (add signing/attestation); the repository is split (sources change, the tag scheme does not); teams ask for version ranges (they must not: pins are the point).
