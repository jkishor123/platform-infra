# gitops/: the application-delivery layer (ADR 0013)

A reference layer for Part 2 of the case: how a team gets a service onto a shared EKS cluster without a ticket, and how it rolls back.
**No real cluster exists.** What is proven here is static (schemas, policy tests, a rule checker) and, optionally, local `kind` clusters
(`local/run-gitops.sh`, and the long-lived demo `local/run-demo.sh` with in-cluster git, apps and observability, ADRs 0018 and 0019); see `docs/TESTING.md` for the exact split.

```
gitops/
  versions.env            pinned chart versions and sha256 digests (platform + security own it)
  bootstrap/              the ONLY objects applied by hand, once per cluster: the `platform` AppProject and the root Application (app-of-apps, ADR 0018)
  platform/               owned by platform + security (Argo CD applies it from Git after the bootstrap)
    apps/                   platform Applications: kube-prometheus-stack, Loki, Grafana Alloy (pinned charts, `platform` project, ADR 0019)
    monitoring/             the monitoring namespace, its NetworkPolicy, the Grafana Loki datasource and the service dashboard (ConfigMaps)
    argocd/values.yaml      Helm values for the Argo CD chart (no SSO or hostname: per cluster)
    projects/               one AppProject per team (+ a locked `default`): one repository, one namespace, no cluster-scoped kinds, a kind whitelist
    applicationsets/        non-prod.yaml: one Application per gitops/env/non-prod/<namespace>/<app> folder; project and namespace come from the path.
                            prod.example.yaml is a DORMANT example (not in any kustomization; release branch, manual sync, a prod cluster)
    tenants/                the team namespace, quota, default LimitRange, default-deny NetworkPolicy
    kyverno/policies/       baseline ValidatingPolicies: non-root, no latest tag, limits, no hostPath/privileged, team label, registry allow-list, ExternalSecret paths
    kyverno/tests/          `kyverno test` cases: 81 expectations, each bad fixture breaks exactly one rule
    external-secrets/       the ClusterSecretStore (SSM Parameter Store, controller's Pod Identity role)
    kustomization.yaml      `kubectl apply -k gitops/platform` applies the platform objects
  templates/service/      the golden-path Helm chart (values.schema.json refuses `latest` and missing identity values)
    workflow/release.yml    a TEMPLATE for a service's own repository: build, push to ECR, open the image-tag pull request
  env/<cluster>/<namespace>/<app>/values.yaml    what a team edits; the image tag is the usual change
  schemas/                vendored kubeconform schemas (checked against SHA256SUMS), so checks need no network
```

## The flow
1. A team copies `templates/service/workflow/release.yml` into its repository. On a merge it builds an image, pushes it to `<account>.dkr.ecr...../<team>/<service>:sha-<12>` (OIDC, no keys) and opens a pull request on this repository that changes one line: `image.tag` in `gitops/env/non-prod/<team>/<service>/values.yaml` (`scripts/bump_image_tag.py` makes and verifies that edit).
2. The team's CODEOWNERS entry approves the pull request; CI (`make gitops-check`) must pass. Merge.
3. Argo CD (pull, nothing in CI holds a cluster credential) renders the chart with that values file into the team's namespace.
4. **Rollback is `git revert` of that pull request.** The cluster converges back; Argo CD also self-heals manual edits.

A new service is a new folder `env/<cluster>/<team>/<service>/values.yaml`. A new team is a tenant manifest, an AppProject, CODEOWNERS lines and a folder (`scripts/check_gitops.py` fails until all exist).

## What a team can and cannot do (enforced where)
| Rule | Where it is checked |
|---|---|
| A team's folder holds values only; no manifests, so no cluster-scoped kinds | `scripts/check_gitops.py` (static); Argo CD AppProject `clusterResourceWhitelist: []` (kind run) |
| Project and namespace come from the folder path, never from a file the team edits | ApplicationSet; `check_gitops.py` evaluates the expressions for every folder |
| One namespace per team, one repository per project, a kind whitelist | AppProject; `check_gitops.py`; Argo CD refuses a violating Application (kind run) |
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
2. `kubectl apply -k gitops/bootstrap`: the `platform` AppProject and the root Application. **That is the last thing applied by hand.** The root Application syncs `gitops/platform` (namespaces, projects, ApplicationSet, policies, the store, the observability Applications) with prune and self-heal, so a platform change is a reviewed pull request (CODEOWNERS platform + security), not a `kubectl apply`.
3. Per cluster, outside Git: the Grafana admin Secret (`monitoring/grafana-admin`, keys `admin-user`, `admin-password`). The kind bootstrap generates one; on a real cluster it comes from the secret store.

`local/bootstrap-kind.sh` does steps 1-3 on a local `kind` cluster, idempotently (a second run changes nothing), with an in-cluster git server standing in for GitHub and the overlay `local/kind/` (ADR 0018). `local/run-demo.sh` is the whole end-to-end harness.

**What remains manual or unbuilt:** the real repository URL, registry account and team placeholders (`docs/EXCEPTIONS.md` section 5); on a real cluster the bootstrap itself (steps 1-2) and the admin Secret; SSO; the production observability design (S3-backed Loki, retention, HA, Alertmanager); EKS Pod Identity associations; the prod promotion flow (the dormant `prod.example.yaml` only shows the shape).

## Checks
`make gitops-check` (also part of `make check` and the CI job `GitOps manifests`; needs `helm`, `kubeconform`, the `kyverno` CLI and PyYAML): chart lint and render with each example's values, `kubeconform -strict` with the vendored schemas, `kyverno test` plus a flipped-expectation control, the chart output run through `kyverno apply`, and `scripts/check_gitops.py` (57 rule tests, each with a negative control). `make gitops-kustomize` builds the real and the kind overlay layers and validates both (and checks the kind-only values stay out of the real layer). `local/run-gitops.sh` and `local/run-demo.sh` are the optional `kind` runs, never in CI.

## Placeholders
Repository URL `jkishor123/platform-infra`, registry account `000000000000`, team names `payments` and `shop`, and `@your-org/...` CODEOWNERS teams: see `docs/EXCEPTIONS.md` section 5.
