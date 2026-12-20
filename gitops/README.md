# gitops/: the application-delivery layer (ADR 0013, 0020)

A reference layer for Part 2 of the case: how a team gets a service onto a shared EKS cluster without a ticket, and how it rolls back.
**No real cluster exists.** What is proven here is static (schemas, policy tests, a rule checker) and, optionally, local `kind` clusters
(the long-lived demo `local/run-demo.sh` with in-cluster Gitea, apps and observability, ADRs 0018 and 0019, and the access harness `local/run-access.sh`, ADR 0020); see `docs/TESTING.md` for the exact split.

```
gitops/
  versions.env            pinned chart versions and sha256 digests (platform + security own it)
  bootstrap/              the ONLY objects applied by hand, once per cluster: the `platform` AppProject and the root Application (app-of-apps, ADR 0018)
  platform/               owned by platform + security (Argo CD applies it from Git after the bootstrap)
    apps/                   platform Applications: kube-prometheus-stack, Loki, Grafana Alloy (pinned charts, `platform` project, ADR 0019)
    monitoring/             the monitoring namespace, its NetworkPolicy, the Grafana Loki datasource and the service dashboard (ConfigMaps)
    argocd/values.yaml      Helm values for the Argo CD chart (no SSO or hostname: per cluster)
    projects/               one AppProject per team (+ a locked `default`): sourceRepos exactly [the team's deploy repo, platform-infra], one namespace, no cluster-scoped kinds, a kind whitelist
    applicationsets/teams/  ONE ApplicationSet per team (payments.yaml, shop.yaml): one Application `<team>-<folder>` per top-level folder of the team's deploy repository;
                            repository, project and namespace are literals written here. payments-prod.example.yaml is a DORMANT example (not in any kustomization)
    tenants/                the team namespace, quota, default LimitRange, default-deny NetworkPolicy
    kyverno/policies/       baseline ValidatingPolicies: non-root, no latest tag, limits, no hostPath/privileged, team label, registry allow-list, ExternalSecret paths
    kyverno/tests/          `kyverno test` cases: 81 expectations, each bad fixture breaks exactly one rule
    external-secrets/       the ClusterSecretStore (SSM Parameter Store, controller's Pod Identity role)
    kustomization.yaml      `kubectl apply -k gitops/platform` applies the platform objects
  templates/service/      the golden-path Helm chart (values.schema.json refuses `latest` and missing identity values)
    workflow/release.yml    a TEMPLATE for a service's own repository: build, push to ECR, open the image-tag pull request on the team's deploy repository
  env/prod/...            a DORMANT example of a production folder (it would live on the `release` branch of the team's deploy repository)
  schemas/                vendored kubeconform schemas (checked against SHA256SUMS), so checks need no network
```
Outside this folder: `examples/team-repos/<team>/` is the seed content of the team deploy repositories (`<service>/values.yaml`, a README and a CODEOWNERS template).

## Repositories and who can write where (ADR 0020)
| Repository | Holds | Who can write |
|---|---|---|
| `platform-infra` | this folder: chart, projects, ApplicationSets, policies, pinned versions | platform team only (protected `main`, CODEOWNERS platform + security) |
| `payments-deploy` | `<service>/values.yaml` of the payments team | payments team only |
| `shop-deploy` | `<service>/values.yaml` of the shop team | shop team only |

Write access to the team's own repository is the only way to deploy. Argo CD reads each repository with its own **read-only** credential, kept as a Secret in the `argocd` namespace (generated at bootstrap, never in Git, never visible to teams).

## The flow
1. A team copies `templates/service/workflow/release.yml` into its repository. On a merge it builds an image, pushes it to `<account>.dkr.ecr...../<team>/<service>:sha-<12>` (OIDC, no keys) and opens a pull request on the team's OWN deploy repository (`<team>-deploy`) that changes one line: `image.tag` in `<service>/values.yaml` (`scripts/bump_image_tag.py` makes and verifies that edit; the bot's token can write that one repository only).
2. The team's reviewers (the CODEOWNERS of its own repository) approve the pull request. Merge.
3. Argo CD (pull, nothing in CI holds a cluster credential) renders the platform chart with that values file into the team's namespace.
4. **Rollback is `git revert` of that pull request.** The cluster converges back; Argo CD also self-heals manual edits.

A new service is a new folder `<service>/values.yaml` in the team's repository (Application `<team>-<service>` appears by itself). Removing a folder removes the Application **and its workloads** (the ApplicationSet controller adds Argo CD's resources finalizer; observed in `run-access.sh` section B). That is the GitOps meaning of "delete", so write access to a team repository is also the right to undeploy its services: protect `main` there and require review.

### How to add a team (platform team; `scripts/check_gitops.py` fails until every item exists)
1. Create the repository `<team>-deploy` (private) and give ONLY the team write access to it; protect `main` (no force push, no deletion). Put the README and CODEOWNERS template from `examples/team-repos/<team>/` in it.
2. In this repository: `tenants/<team>.yaml` (namespace labelled `team: <team>` and the tenant label, quota, default-deny), `projects/<team>.yaml` (`sourceRepos` exactly `[<team>-deploy, platform-infra]`, one destination, empty cluster whitelist, the `deployer` role), `applicationsets/teams/<team>.yaml` (copy payments.yaml and change the team name only), the entries in `platform/kustomization.yaml`, the seed folder `examples/team-repos/<team>/`. The team id must not be a dash-prefix of another team id.
3. Create a read-only credential for `<team>-deploy` and store it as a Secret labelled `argocd.argoproj.io/secret-type: repository` in `argocd` (out of Git; the kind bootstrap does this with `local/gitea_setup.py`, a real cluster uses a GitHub App or a deploy key from the secret store).
4. Add the team's group to the AppProject role (SSO group mapping is per cluster) and send the team the repository link.

## What a team can and cannot do (enforced where)
| Rule | Where it is checked |
|---|---|
| A team's folder holds values only; no manifests, so no cluster-scoped kinds | `scripts/check_gitops.py` (static); Argo CD AppProject `clusterResourceWhitelist: []` (kind run) |
| Repository, project and namespace of an app are written by the platform team, never by a file a team edits | One ApplicationSet per team with literals; `check_gitops.py` refuses any template expression there, any `templatePatch`, any other generator type |
| Only the team's own repository (and the platform chart) can feed its apps; one namespace per team; a kind whitelist | AppProject `sourceRepos` exactly `[own repo, platform-infra]`; `check_gitops.py`; Argo CD refuses a violating Application (`run-access.sh` section C) |
| Only the team can write to its repository | Repository permissions (Gitea models them locally, `run-access.sh` section A; GitHub teams/rulesets are NOT proven) |
| A team cannot create Applications | `application.namespaces: ""`, project roles without create (offline RBAC check, section D); a manifest in a team repository is never applied (section B) |
| Images: explicit tag, never `latest`, allowed registry | values schema, `check_gitops.py`, Kyverno `disallow-latest-tag` and `restrict-image-registries` |
| Pods: non-root, limits, no hostPath/privileged, team label | Kyverno policies (CLI tests in CI; admission on `kind`) |
| An ExternalSecret reads only `/<its namespace>/...` through the platform store | Kyverno `restrict-externalsecret-paths` |
| The secret path the chart reads is a path a catalog module publishes | `scripts/check_gitops.py` (contract rule) |

## Secrets and the infrastructure contract
Connection details published by the Terraform catalog modules (SSM, `/<team>/<service>/<env>/<resource>/<attribute>`) are read through External Secrets Operator into a Kubernetes Secret named `<service>-config`. In `values.yaml`:
```yaml
externalSecret:
  enabled: true
  data:
    - {secretKey: JOBS_QUEUE_URL, resource: jobs, attribute: queue_url}   # reads /payments/checkout/sandbox/jobs/queue_url
```
`check_gitops.py` reads each module's `ssm_prefix` and published attributes from its `main.tf` and fails when the chart, an example or a module disagree, or when no stack under `live/` creates that module instance. Secrets Manager values (for example an RDS master password) are **not** mapped: the RDS module enables IAM database authentication so a service need not hold one.
Workload identity is EKS Pod Identity: the chart creates a ServiceAccount named after the service; the association to an `iam/service-role` role is made in Terraform, keyed on namespace and name. `kind` has no Pod Identity.

## Bootstrap order (per cluster, once, by the platform team)
1. Install External Secrets, Kyverno and Argo CD from the pinned charts (`versions.env`; verify each archive's sha256 first). Argo CD uses `platform/argocd/values.yaml`.
2. `kubectl apply -k gitops/bootstrap`: the `platform` AppProject and the root Application. **That is the last thing applied by hand.** The root Application syncs `gitops/platform` (namespaces, projects, the per-team ApplicationSets, policies, the store, the observability Applications) with prune and self-heal, so a platform change is a reviewed pull request (CODEOWNERS platform + security), not a `kubectl apply`.
3. Per cluster, outside Git: the Grafana admin Secret (`monitoring/grafana-admin`, keys `admin-user`, `admin-password`) and one read-only repository credential Secret per repository in `argocd`. The kind bootstrap generates all of them; on a real cluster they come from the secret store.

`local/bootstrap-kind.sh` does steps 1-3 on a local `kind` cluster, idempotently (a second run changes nothing), with an in-cluster **Gitea** standing in for GitHub (org, users, three repositories, per-repository permissions, protected `main`, read-only Argo CD tokens: `local/gitea_setup.py`, ADR 0020) and the overlay `local/kind/` (ADR 0018). Gitea models permission semantics; it is **not GitHub**. `local/run-demo.sh` is the whole end-to-end harness, `local/run-access.sh` the access harness.

**Migrating a cluster that still has the old shared `non-prod` ApplicationSet:** delete it once before the platform sync (`kubectl -n argocd delete applicationset non-prod`). Its Applications have no finalizer, so the workloads keep running and the per-team ApplicationSets adopt the same names; otherwise the new ApplicationSets fail with "already owned by another ApplicationSet" and the platform sync waits on them (it prunes last).

**What remains manual or unbuilt:** the real repository URL, registry account and team placeholders (`docs/EXCEPTIONS.md` section 5); on a real cluster the bootstrap itself (steps 1-2) and the admin Secret; SSO; the production observability design (S3-backed Loki, retention, HA, Alertmanager); EKS Pod Identity associations; the prod promotion flow (the dormant `payments-prod.example.yaml` only shows the shape); real GitHub teams, rulesets, GitHub App or deploy-key credentials and SSO group mapping (unproven, ADR 0020).

## Checks
`make gitops-check` (also part of `make check` and the CI job `GitOps manifests`; needs `helm`, `kubeconform`, the `kyverno` CLI and PyYAML): chart lint and render with each example's values, `kubeconform -strict` with the vendored schemas, `kyverno test` plus a flipped-expectation control, the chart output run through `kyverno apply`, and `scripts/check_gitops.py` (112 rule tests, each with a negative control; the per-team rules are mutation-checked). `make gitops-kustomize` builds the real and the kind overlay layers and validates both (and checks the kind-only values stay out of the real layer). `local/run-demo.sh` (`make kind-demo`) and `local/run-access.sh` (`make kind-access`) are the optional `kind` runs, never in CI.

## Placeholders
Repository URLs `jkishor123/platform-infra`, `jkishor123/payments-deploy`, `jkishor123/shop-deploy`, registry account `000000000000`, team names `payments` and `shop`, and `@your-org/...` CODEOWNERS teams: see `docs/EXCEPTIONS.md` section 5.
