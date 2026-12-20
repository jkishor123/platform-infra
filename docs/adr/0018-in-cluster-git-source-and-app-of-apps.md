# ADR 0018: In-cluster git source for the kind demo, a kustomize overlay, and an app-of-apps for the platform layer

- Status: accepted (owner-approved plan, 2026-12-20). **Decision 1 (the git daemon) and the `non-prod` ApplicationSet are superseded by ADR 0020** (Gitea, one deploy repository and one ApplicationSet per team); decisions 2-4 stand
- Date: 2026-12-20

## Context
`local/run-gitops.sh` (ADR 0013) rewrites a scratch copy of `gitops/` with `sed`, applies the platform layer by hand with `kubectl apply -k`, and is a one-shot test. Two gaps follow. (1) The README says changes to `gitops/platform` "are applied by hand until a platform-owned Application is added". (2) There is no long-lived local cluster on which to demo a release, a bad commit and a rollback, or to run an observability stack. Constraints: local only (Docker Desktop + kind), no push to GitHub, no weakening of the team policies, nothing in CI that needs a cluster.

## Decisions and options
### 1. Where the cluster reads Git from
| Option | Security | Gov/PCI | Resil. | Scale | Cost | Dev friction | Reversibility |
|---|---|---|---|---|---|---|---|
| A. Real GitHub repository | M: needs a credential in the cluster | H: real audit trail | H | H | H | L: every demo change is a push and a PR | n/a |
| **B. A git server pod inside the cluster, seeded from the working tree (chosen)** | H: no credential, NetworkPolicy lets only Argo CD read it | n/a (demo) | L: emptyDir, lost with the pod (a re-seed restores it) | n/a | H | H: edit, seed, watch | H: one folder, delete the namespace |
| C. Argo CD `file://` or a hostPath mount | M: hostPath into the node | n/a | L | n/a | H | M | M |
Chosen: B. Protocol: `git://` served by `git daemon` (the small, unauthenticated protocol with `receive-pack`), not HTTP: an HTTP smart server needs a CGI wrapper and a web server for no gain on a cluster-internal, throw-away repository. Deviation from the brief ("over http"), recorded. The image is built locally (`local/kind/gitserver`, non-root uid 10001, read-only root filesystem, resource limits) and loaded into kind. Unauthenticated write access is acceptable only because the Service is ClusterIP behind a NetworkPolicy and the cluster is a laptop kind cluster; it must never be copied to a real cluster.

### 2. How the kind cluster differs from the committed layer
| Option | Security | Gov/PCI | Dev friction | Reversibility | Result |
|---|---|---|---|---|---|
| A. `sed` a scratch copy (as `run-gitops.sh` does) | M: the thing tested is not the committed file | L: no reviewable diff | M | H | Rejected for the long-lived demo |
| **B. A kustomize overlay `local/kind/platform` over `gitops/platform`, plus optional per-app values files `local/kind/values/` (chosen)** | H: the committed files are untouched; the diff to production is one reviewable folder | H | H | H | The overlay adds the local image prefix to the registry allow-list (the ECR rule stays), swaps the repository URL, and swaps the secret store for a `fake` provider |
| C. Edit the real policies for kind | L | L | H | L | Forbidden by the owner |
The image tag stays in the committed `gitops/env/.../values.yaml` (so `bump_image_tag.py` and the release flow are the real ones); only the repository (`kind.local/<team>/<service>`), replica count and HPA switch are overridden by the kind values file, which the ApplicationSet reads with `ignoreMissingValueFiles`.

### 3. Who applies `gitops/platform` after bootstrap
| Option | Security | Gov/PCI | Resil. | Dev friction | Reversibility |
|---|---|---|---|---|---|
| A. By hand (`kubectl apply -k`, today) | M: a human with cluster-admin per change | L: drift between Git and cluster, no record | L | L | H |
| **B. One platform Application (app-of-apps) in an AppProject `platform` (chosen)** | M-H: the project may create cluster-scoped kinds, but only from this repository and only the listed destinations; changes need the CODEOWNERS approval the folder already has | H: Git is the record, self-heal reverts drift | H | H | H |
| C. Argo CD ApplicationSet that also generates the platform app | M | M | M | M | M: needless indirection |
Chosen: B. The root Application is the only object applied by hand (`gitops/bootstrap/platform-root.yaml`; for kind `local/kind/bootstrap/platform-root.yaml`, which points at the overlay path). Platform and team AppProjects stay separate: the `platform` project may use cluster-scoped kinds, team projects may not. Risk: the `platform` project is powerful; it is limited to this repository and mutating it needs CODEOWNERS (platform + security). Pruning is on, so deleting a file deletes the object.

### 4. Platform namespaces and Kyverno
The baseline policies cover **every** namespace except an explicit exempt list in each policy's `matchConditions` (`kube-system`, `kube-public`, `kube-node-lease`, `argocd`, `kyverno`, `external-secrets`). Decision: add `monitoring` to that list in the real policies (the observability stack of ADR 0019 is platform-owned and runs images and privileges no team policy fits: node-exporter needs hostPath), and exempt `gitserver` (kind only) through the kind overlay. Teams are not affected: no tenant namespace is exempt. Alternatives rejected: editing the policies per workload (a long exception list), or labelling `monitoring` as a tenant (it would then need an AppProject and a team). The exemption is a reviewed change to seven files (CODEOWNERS platform + security). `scripts/check_gitops.py` fails if the seven lists differ from each other or from the platform list, if a tenant namespace is exempt, or if a platform namespace carries the tenant label.

## Consequences
- The long-lived demo replaced `local/run-gitops.sh`, which was retired in ADR 0020's run (its extra assertions - secrets contract, Kyverno admission denials, self-heal, project boundaries - moved into `local/run-access.sh`).
- The demo proves Git-to-cluster mechanics, refusal of a bad tag and rollback by `git revert` against the real chart, ApplicationSet, AppProjects and Kyverno policies, with these differences: a local image prefix, a fake secret store, one replica, no HPA.
- The git server loses its data when its pod restarts; `local/seed-gitserver.sh` restores it from the working tree.

## Revisit when
The environments move to a separate repository (ADR 0013 option 2-B), when a real cluster exists (the app-of-apps path and `gitops/bootstrap` become the production bootstrap), or if the unauthenticated git server is ever proposed outside a laptop.
