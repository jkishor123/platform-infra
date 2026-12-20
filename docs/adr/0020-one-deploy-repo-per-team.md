# ADR 0020: One deploy repository per team, platform-owned Applications

- Status: accepted (owner-approved plan, 2026-12-20; supersedes the repository layout of ADR 0013 section "environments repo" and the shared `non-prod` ApplicationSet of ADR 0018)
- Date: 2026-12-20

## Context
Today all teams deploy from one repository (`jkishor123/platform-infra`, folder `gitops/env/non-prod/<team>/<app>`). Both team AppProjects list that same repository in `sourceRepos`. Separation between teams is a folder convention plus CODEOWNERS. GitHub cannot give write access to a folder, so the real control is "a reviewer from the right team approved the pull request". That is a review control, not an access control: any contributor to the repository can push a branch, and a mistake in CODEOWNERS or in a ruleset turns into cross-team deployment rights.

Required outcome (owner): a team's apps can deploy **only** from that team's own deploy repository; write access to that repository is the only way to deploy; only that team's members can write to it. The team id stays `payments` and `shop` (the owner chose "payments", not "checkout"; checkout remains a service inside payments).

## Options considered
| Option | Security | Governance / PCI | Resiliency | Scalability | Cost | Dev friction | Reversibility |
|---|---|---|---|---|---|---|---|
| A. Keep one monorepo, folder per team (today) | L: write is repo-wide; folder separation is review only | M: one audit trail, but the "who may write where" answer is a CODEOWNERS file | H | H: nothing to create per team | H | H: one place, one PR flow | n/a (baseline) |
| **B. One deploy repo per team + one platform repo (chosen)** | H: write access is per repository; Argo CD credentials and AppProject `sourceRepos` are per repository | H: "who can deploy payments" is one team membership list; a QSA can read it off the repository settings | H: a broken team repo cannot break another team's sync | M: one repo + one ApplicationSet + one AppProject per team (scripted, checked) | H: repositories are free | M: two repos per team to look at (chart in platform repo, values in team repo) | M: merging repos later is a copy of folders |
| C. One repo per service | H: finest write control | M: hundreds of repos to audit and to hold credentials for | H | L: 80 developers, many services: repo, credential, ApplicationSet entry per service | M | L: a service owner must manage repo settings | L |

Scored against the lenses of CLAUDE.md. Plain words: A is cheap but its isolation is a promise made by a file. C isolates more than the problem needs (the unit of ownership in the case is the team, and one team deploys several services). B puts the boundary where the ownership is, and it is the smallest change that turns "review" into "access".

## Decision
**B.** Repositories:
- `platform-infra`: platform team only. Holds the golden-path chart (`gitops/templates/service`), AppProjects, ApplicationSets, policies, pinned versions, the bootstrap.
- `payments-deploy`, `shop-deploy`: one per team. They hold only `<service>/values.yaml` (plus a README and a CODEOWNERS template that the team owns).

Applications are **platform-owned**. There is one ApplicationSet per team in `platform-infra` (`gitops/platform/applicationsets/teams/<team>.yaml`). In that file the repository, the AppProject and the destination namespace are **literals**, never derived from anything in a team repository. The only things taken from the team repository are the folder name (the app name, `<team>-<folder>`) and the path of `values.yaml`. The chart comes from `platform-infra` (read-only for teams) and the values from the team repository through `$values`.

Each team AppProject: `sourceRepos` is exactly `[the team's deploy repo, platform-infra]`; one destination (its namespace); empty `clusterResourceWhitelist`; the existing `namespaceResourceWhitelist`; `application.namespaces: ""` stays so a team cannot create Applications; the `deployer` role (get + sync on own apps only) stays.

Argo CD reads each repository with a **read-only credential** held as a Secret in the `argocd` namespace (label `argocd.argoproj.io/secret-type: repository`), created at bootstrap, never in Git, never visible to teams.

Local test server: the unauthenticated `git daemon` is replaced by **Gitea** in kind (pinned image, sqlite, no ingress). It models repository-level permissions, protected branches and read-only tokens. It is **not GitHub** (see "what stays unproven").

What would change my mind:
- If teams grow past about 30 and a repo per team becomes a creation burden: generate repos, ApplicationSets and AppProjects from one team registry file (Terraform `github` provider, `modules/github/repo-settings`), still option B.
- If one team needs different rights per service (for example a PCI service that only five people may deploy): split that service into option C for that team only.
- If the GitHub plan cannot enforce per-repository teams and rulesets for the number of repositories: back to A with rulesets by path (GitHub "push rulesets" restrict paths in Enterprise Cloud).

## Threat model
Actors: platform engineer (platform team), team member (writes to its own deploy repo), compromised team member (an attacker with that member's Git write rights), compromised CI token of a team repository, anyone else.

| Actor | Can | Cannot (and what enforces it) |
|---|---|---|
| Team member (payments) | Push `<service>/values.yaml` to `payments-deploy`; Argo CD syncs it into the `payments` namespace through the golden-path chart; use the `deployer` role on `payments/*` (get, sync) | Push to `shop-deploy` or `platform-infra` (repository permissions; 403 in the harness). Create Applications, ApplicationSets or AppProjects (`application.namespaces: ""`, RBAC without create; AppProject lists no such kinds). Change the chart, the project, the namespace or the repo of an Application (those live in `platform-infra`) |
| Compromised payments member | Deploy any chart-valid, policy-valid workload into `payments` (any image from an allowed registry, any env value, a larger replica count within the quota); read/modify only payments data | Reach another namespace (AppProject destination and a literal namespace in the ApplicationSet); create a cluster-scoped object (empty `clusterResourceWhitelist`); render a kind outside the whitelist; use `latest`, a foreign registry, root, hostPath, no limits (chart schema and Kyverno baseline); name a folder like another team's service (still deploys to `payments` as `payments-<folder>`) |
| Compromised payments member who edits `values.yaml` to claim `team: shop` | Change a label value on their own objects | Deploy into `shop` (the namespace is the release namespace, set by the platform file; the AppProject refuses any other) |
| Platform engineer | Merge to `platform-infra` main (protected: only the platform team, no force push) | Nothing outside the platform repo's permissions; review by CODEOWNERS security remains on GitHub (unproven here) |
| Someone with Argo CD admin | Create an Application (for example project `payments`, source `shop-deploy`) | Make it deploy: the AppProject refuses a repository that is not in `sourceRepos`, an unlisted repository, and another team's namespace (harness checks, created with admin rights on purpose) |
| Anyone with read access to a team repo | Read values | Read the Argo CD credentials (separate cluster Secrets; teams have no cluster access) |

Residual risks, stated plainly:
- A compromised member can still deploy a bad but policy-valid workload to their own namespace. The control is the blast radius (quota, NetworkPolicy default deny, no cluster scope), not prevention.
- The Argo CD credential is a bearer token with read access to one repository. Leaking it exposes that repository's values, not write.
- The platform repo remains the trust root: whoever can write `platform-infra` main can change every project. Protected branch, CODEOWNERS (platform + security) and review are the controls.
- The release workflow template mints a GitHub App token whose scope is a workflow input: it is a control only with one App per team installed on that team's repository alone, the key in a protected Environment, and `main` of the deploy repository protected with review (bot not on the bypass list). Not modelled by Gitea; the local `main` accepts a direct push by the team user.
- Chart changes reach every team at once (shared chart). Pinning the chart revision per team is a possible follow-up; today the ApplicationSets track `main`.

## What stays unproven (Gitea is not GitHub)
Proven locally: repository-level write permissions (403 for outsiders), a protected `main` with a push allow-list and no force push, read-only per-repository tokens used by Argo CD, the AppProject refusals above, Argo RBAC decisions evaluated offline with the real `argocd` CLI. Not proven: GitHub organization teams and their nesting, repository rulesets and CODEOWNERS enforcement, required reviews, GitHub App or deploy-key credentials for Argo CD, SSO group to `payments-team` mapping in Argo CD (the AppProject role binds a group name; the OIDC `groups` claim is not tested), the creation of repositories by code (Terraform `github` provider), secret scanning and branch rules at scale.

## Consequences
- `gitops/env/non-prod/<team>/<svc>/values.yaml` moves to `examples/team-repos/<team>/<svc>/values.yaml` (seed content of the team repository). The shared `non-prod` ApplicationSet is removed. The dormant prod example stays dormant and consistent with the new shape.
- `scripts/check_gitops.py` enforces the per-team shape (one ApplicationSet, one project, one namespace, one repository per team; literals; no cross-team references).
- CODEOWNERS no longer needs per-team `gitops/env` lines; each team repository carries its own CODEOWNERS template.
- Onboarding a team costs: one repository, one ApplicationSet, one AppProject, one tenant manifest, one credential (a documented checklist in `gitops/README.md`).

## Revisit when
The team count passes about 30, a team asks for per-service write control, the GitHub plan changes, or Argo CD gets real SSO groups (then test the group claim end to end).
