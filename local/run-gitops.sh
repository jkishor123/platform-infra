#!/usr/bin/env bash
# OPTIONAL, developer-run harness for the GitOps layer (ADR 0013). NEVER run in CI (it pulls images, needs Docker and about 4 GB of memory).
# Creates ONE throwaway kind cluster named platform-gitops-local (and deletes only that one), installs the pinned Argo CD, Kyverno and
# External Secrets charts (sha256-verified), applies the platform manifests from a scratch copy, lets Argo CD sync the two example apps from a
# git server running inside the cluster, and checks health, tenant isolation, Kyverno admission and that a `git revert` rolls a release back.
#
# What the scratch copy changes (the committed files are untouched): the repository URL (the in-cluster git server), the registry
# placeholder (the policy and the examples use ghcr.io/stefanprodan/, a public image that runs as non-root), the container port, and the
# ClusterSecretStore (a `fake` provider holding the four values, because there is no AWS). Everything else is the committed layer.
# NOT covered: EKS specifics (Pod Identity, VPC CNI, managed add-ons, node groups), real SSM/Secrets Manager reads, the controller role's IAM
# scope, the image build and ECR push, the release pull request, Argo CD UI/SSO, and any version other than the pinned ones.
# Uses only: Docker, the local kind/helm/kubectl/git binaries, the network for images and the pinned chart archives. No AWS, no credentials.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLUSTER=platform-gitops-local            # the ONLY cluster this script creates or deletes
export PATH="/usr/local/bin:$ROOT/.tools/bin:$PATH"
# shellcheck disable=SC1091
. "$ROOT/gitops/versions.env"
unset AWS_PROFILE AWS_SESSION_TOKEN AWS_SECURITY_TOKEN AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_ENDPOINT_URL
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=harness GIT_AUTHOR_EMAIL=harness@example.invalid GIT_COMMITTER_NAME=harness GIT_COMMITTER_EMAIL=harness@example.invalid
W="$(mktemp -d)"
export KUBECONFIG="$W/kubeconfig"        # never the user's ~/.kube/config
PF_PID=""
cleanup() {
  [ -n "$PF_PID" ] && kill "$PF_PID" >/dev/null 2>&1 || true
  if [ "${KEEP_CLUSTER:-0}" = 1 ]; then echo "KEEP_CLUSTER=1: leaving $CLUSTER (delete with: kind delete cluster --name $CLUSTER)"; else kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true; fi
  rm -rf "$W" || true
}
trap cleanup EXIT
pass() { echo "PASS  $*"; echo x >>"$W/passes"; }  # a file, because some checks run in pipe subshells
fail() { echo "FAIL  $*"; exit 1; }
eq() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (got '$2', want '$3')"; }
kc() { kubectl "$@"; }
# wait_for <description> <seconds> <command...>: poll until the command succeeds
wait_for() { local d="$1" t="$2"; shift 2; local i=0; until "$@" >/dev/null 2>&1; do i=$((i + 5)); [ "$i" -ge "$t" ] && fail "timeout ($t s): $d"; sleep 5; done; pass "$d"; }
for b in docker kind helm kubectl git python3 shasum; do command -v "$b" >/dev/null || { echo "missing tool: $b"; exit 2; }; done
docker info >/dev/null 2>&1 || { echo "Docker is not running"; exit 2; }

REPO_URL_OLD="https://github.com/jkishor123/platform-infra.git"
GITSVC="gitserver.gitserver.svc.cluster.local"
REPO_URL_NEW="git://$GITSVC/repo.git"
REG_OLD="000000000000.dkr.ecr.eu-central-1.amazonaws.com/"
REG_NEW="ghcr.io/stefanprodan/"
IMG_TAG_1="6.7.1"; IMG_TAG_2="6.7.0"

# ---------- 1. scratch copy of the layer, rewritten for the cluster ----------
S="$W/repo"; mkdir -p "$S"
cp -R "$ROOT/gitops" "$S/gitops"; mkdir -p "$S/scripts"; cp "$ROOT/scripts/bump_image_tag.py" "$S/scripts/"
grep -rl "$REPO_URL_OLD" "$S/gitops/platform" | while read -r f; do sed -i.bak "s#$REPO_URL_OLD#$REPO_URL_NEW#g" "$f"; done
sed -i.bak "s#$REG_OLD#$REG_NEW#g" "$S/gitops/platform/kyverno/policies/restrict-image-registries.yaml"
for v in "$S"/gitops/env/non-prod/*/*/values.yaml; do
  sed -i.bak -e "s#repository: .*#repository: ${REG_NEW}podinfo#" -e "s#tag: \".*\"#tag: \"$IMG_TAG_1\"#" "$v"
  # podinfo listens on 9898. No metrics-server on kind, so the HPA would stay unhealthy: use a fixed replica count (the HPA is only schema-checked).
  printf 'containerPort: 9898\nprobes: {path: /healthz}\nautoscaling: {enabled: false}\nreplicaCount: 2\n' >>"$v"
done
# a fake secret store instead of AWS SSM: same name, same kind, the four values the examples read
cat >"$S/gitops/platform/external-secrets/cluster-secret-store.yaml" <<'YAML'
apiVersion: external-secrets.io/v1
kind: ClusterSecretStore
metadata:
  name: aws-parameter-store
spec:
  conditions:
    - namespaceSelector:
        matchLabels:
          platform.ztask.com/tenant: "true"
  provider:
    fake:
      data:
        - {key: /payments/checkout/sandbox/jobs/queue_url, value: "https://sqs.example.invalid/jobs"}
        - {key: /payments/checkout/sandbox/uploads/bucket_name, value: "payments-uploads"}
        - {key: /shop/storefront/sandbox/orders/queue_url, value: "https://sqs.example.invalid/orders"}
        - {key: /shop/storefront/sandbox/media/bucket_name, value: "shop-media"}
YAML
find "$S" -name '*.bak' -delete
( cd "$S" && git init -q -b main && git add -A && git commit -q -m "initial environments" )
pass "scratch copy of gitops/ rewritten (repo URL, registry, port, fake store) and committed"

# ---------- 2. verified chart archives ----------
fetch_chart() { # name url sha
  ( cd "$W" && helm pull "$2" >/dev/null ) || fail "helm pull $1"
  local f; f="$(ls "$W"/"$1"-*.tgz 2>/dev/null | head -1)"; [ -n "$f" ] || fail "chart archive for $1 not found"
  eq "chart $1 sha256 matches gitops/versions.env" "$(shasum -a 256 "$f" | cut -d' ' -f1)" "$3"
}
fetch_chart argo-cd "$ARGOCD_CHART_URL" "$ARGOCD_CHART_SHA256"
fetch_chart kyverno "$KYVERNO_CHART_URL" "$KYVERNO_CHART_SHA256"
fetch_chart external-secrets "$ESO_CHART_URL" "$ESO_CHART_SHA256"

# ---------- 3. the cluster ----------
if kind get clusters 2>/dev/null | grep -qx "$CLUSTER"; then echo "a stale $CLUSTER exists (from an interrupted run): deleting it"; kind delete cluster --name "$CLUSTER" >/dev/null; fi
kind create cluster --name "$CLUSTER" --kubeconfig "$KUBECONFIG" --wait 180s >/dev/null 2>&1 || fail "kind create cluster"
pass "kind cluster $CLUSTER created (Kubernetes $(kc version -o json | python3 -c 'import sys,json;print(json.load(sys.stdin)["serverVersion"]["gitVersion"])'))"
eq "kubectl talks to the harness cluster only" "$(kc config current-context)" "kind-$CLUSTER"

# ---------- 4. install the pinned platform components ----------
kc create namespace external-secrets >/dev/null; kc create namespace kyverno >/dev/null; kc create namespace argocd >/dev/null
helm install external-secrets "$W"/external-secrets-*.tgz -n external-secrets --wait --timeout 6m >/dev/null 2>&1 || fail "helm install external-secrets"
pass "External Secrets Operator $ESO_CHART_VERSION installed"
helm install kyverno "$W"/kyverno-*.tgz -n kyverno --wait --timeout 8m >/dev/null 2>&1 || fail "helm install kyverno"
pass "Kyverno $KYVERNO_CHART_VERSION installed"
helm install argocd "$W"/argo-cd-*.tgz -n argocd -f "$S/gitops/platform/argocd/values.yaml" --set 'configs.cm.timeout\.reconciliation=30s' --set dex.enabled=false --wait --timeout 8m >/dev/null 2>&1 || fail "helm install argo-cd"
pass "Argo CD $ARGOCD_CHART_VERSION installed with gitops/platform/argocd/values.yaml"

# ---------- 5. an in-cluster git server (the repository Argo CD watches) ----------
kc create namespace gitserver >/dev/null
cat <<'YAML' | kc apply -f - >/dev/null
apiVersion: apps/v1
kind: Deployment
metadata: {name: gitserver, namespace: gitserver}
spec:
  replicas: 1
  selector: {matchLabels: {app: gitserver}}
  template:
    metadata: {labels: {app: gitserver}}
    spec:
      containers:
        - name: git
          image: alpine:3.22
          command: ["sh", "-c", "apk add --no-cache git git-daemon >/dev/null && git config --global --add safe.directory '*' && mkdir -p /srv/git && git init -q --bare -b main /srv/git/repo.git && exec git daemon --reuseaddr --base-path=/srv/git --export-all --enable=receive-pack --verbose /srv/git"]
          ports: [{containerPort: 9418}]
          readinessProbe: {tcpSocket: {port: 9418}, periodSeconds: 3}
---
apiVersion: v1
kind: Service
metadata: {name: gitserver, namespace: gitserver}
spec:
  selector: {app: gitserver}
  ports: [{port: 9418, targetPort: 9418}]
YAML
wait_for "in-cluster git server is ready" 240 kc -n gitserver wait --for=condition=Available deployment/gitserver --timeout=5s
kc -n gitserver port-forward svc/gitserver 19418:9418 >/dev/null 2>&1 & PF_PID=$!
sleep 3
git -C "$S" remote add origin git://127.0.0.1:19418/repo.git
git -C "$S" push -q origin main || fail "push to the in-cluster git server"
pass "environments repository pushed to $REPO_URL_NEW"

# ---------- 6. apply the platform layer ----------
wait_for "Kyverno ValidatingPolicy CRD is served" 120 kc get crd validatingpolicies.policies.kyverno.io
wait_for "External Secrets CRDs are served" 120 kc get crd externalsecrets.external-secrets.io clustersecretstores.external-secrets.io
# the admission webhooks need a moment after the pods are Ready, so retry the apply
ok=0; for i in 1 2 3 4 5 6; do kc apply -k "$S/gitops/platform" >"$W/apply.log" 2>&1 && { ok=1; break; }; sleep 10; done
[ "$ok" = 1 ] || { cat "$W/apply.log"; fail "kubectl apply -k gitops/platform"; }
pass "kubectl apply -k gitops/platform (tenants, projects, ApplicationSet, 7 policies, secret store)"
eq "7 Kyverno policies exist" "$(kc get validatingpolicies.policies.kyverno.io -o name | wc -l | tr -d ' ')" "7"
eq "2 AppProjects plus the locked default" "$(kc -n argocd get appprojects -o name | wc -l | tr -d ' ')" "3"

# ---------- 7. Argo CD syncs the examples ----------
refresh() { kc -n argocd annotate application "$1" argocd.argoproj.io/refresh=hard --overwrite >/dev/null 2>&1 || true; }
app_state() { kc -n argocd get application "$1" -o jsonpath='{.status.sync.status}/{.status.health.status}' 2>/dev/null; }
wait_for "ApplicationSet generated payments-checkout and shop-storefront" 180 sh -c "kubectl -n argocd get application payments-checkout shop-storefront"
for a in payments-checkout shop-storefront; do refresh "$a"; done
wait_for "payments-checkout is Synced and Healthy" 360 sh -c "[ \"\$(kubectl -n argocd get application payments-checkout -o jsonpath='{.status.sync.status}/{.status.health.status}')\" = Synced/Healthy ]"
wait_for "shop-storefront is Synced and Healthy" 360 sh -c "[ \"\$(kubectl -n argocd get application shop-storefront -o jsonpath='{.status.sync.status}/{.status.health.status}')\" = Synced/Healthy ]"
eq "payments-checkout belongs to project payments" "$(kc -n argocd get application payments-checkout -o jsonpath='{.spec.project}')" "payments"
eq "shop-storefront deploys into namespace shop" "$(kc -n argocd get application shop-storefront -o jsonpath='{.spec.destination.namespace}')" "shop"
eq "checkout runs the pinned image" "$(kc -n payments get deploy checkout -o jsonpath='{.spec.template.spec.containers[0].image}')" "${REG_NEW}podinfo:$IMG_TAG_1"
eq "checkout has 2 ready replicas" "$(kc -n payments get deploy checkout -o jsonpath='{.status.readyReplicas}')" "2"
eq "checkout pods carry the team label" "$(kc -n payments get pods -l app.kubernetes.io/name=checkout -o jsonpath='{.items[0].metadata.labels.team}')" "payments"

# ---------- 8. secrets: the ExternalSecret reads the catalog path from the (fake) store ----------
wait_for "the ExternalSecret in payments is Ready" 120 sh -c "[ \"\$(kubectl -n payments get externalsecret checkout-config -o jsonpath='{.status.conditions[?(@.type==\"Ready\")].status}')\" = True ]"
eq "Secret checkout-config holds JOBS_QUEUE_URL from /payments/checkout/sandbox/jobs/queue_url" "$(kc -n payments get secret checkout-config -o jsonpath='{.data.JOBS_QUEUE_URL}' | base64 -d)" "https://sqs.example.invalid/jobs"
eq "shop's secret holds its own bucket name" "$(kc -n shop get secret storefront-config -o jsonpath='{.data.MEDIA_BUCKET}' | base64 -d)" "shop-media"

# ---------- 9. Kyverno blocks what the baseline forbids (admission, not just the CLI) ----------
deny() { # description [who] (yaml on stdin); who = kyverno (default) or any (Pod Security Admission may answer first)
  local d="$1" who="${2:-kyverno}"; local out; out="$(kc -n payments apply --dry-run=server -f - 2>&1 || true)"
  if [ "$who" = kyverno ]; then echo "$out" | grep -qi "kyverno" || fail "not denied by Kyverno: $d -> $out"; fi
  echo "$out" | grep -qiE "denied|violat|blocked|forbidden" && pass "denied at admission ($who): $d" || fail "not denied: $d -> $out"
}
base_pod() { cat <<YAML
apiVersion: v1
kind: Pod
metadata: {name: probe, namespace: payments, labels: {team: payments}}
spec:
  securityContext: {seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: c
      image: $1
      securityContext: {runAsNonRoot: $2, allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
      resources: {requests: {cpu: 10m, memory: 16Mi}, limits: {cpu: 50m, memory: 32Mi}}
YAML
}
base_pod "${REG_NEW}podinfo:latest" true | deny "a :latest tag"
base_pod "docker.io/library/busybox:1.36" true | deny "an image from another registry"
# the namespace also enforces the Pod Security "restricted" profile, which answers first for root; Kyverno's own rule is covered by `kyverno test`
base_pod "${REG_NEW}podinfo:$IMG_TAG_1" false | deny "a container that may run as root (Pod Security Admission or Kyverno)" any
base_pod "${REG_NEW}podinfo:$IMG_TAG_1" true | sed 's/team: payments/foo: bar/' | deny "a pod without the team label"
base_pod "${REG_NEW}podinfo:$IMG_TAG_1" true | kc -n payments apply --dry-run=server -f - >/dev/null 2>&1 && pass "Kyverno admits a compliant pod (control)" || fail "a compliant pod was refused"
cat <<YAML | deny "an ExternalSecret that reads another team's path"
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata: {name: steal, namespace: payments}
spec:
  secretStoreRef: {kind: ClusterSecretStore, name: aws-parameter-store}
  target: {name: steal}
  data:
    - {secretKey: K, remoteRef: {key: /shop/storefront/sandbox/orders/queue_url}}
YAML

# ---------- 10. Argo CD project boundaries (tenant isolation) ----------
probe_app() { # name project namespace repo
  cat <<YAML | kc apply -f - >/dev/null
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: $1, namespace: argocd}
spec:
  project: $2
  source: {repoURL: $4, path: gitops/templates/service, targetRevision: main}
  destination: {server: https://kubernetes.default.svc, namespace: $3}
YAML
  sleep 8; refresh "$1"; sleep 8
  kc -n argocd get application "$1" -o jsonpath='{.status.conditions[*].message}' 2>/dev/null
}
msg="$(probe_app probe-ns payments shop "$REPO_URL_NEW")"
echo "$msg" | grep -qE "not permitted in project|do not match any of the allowed destinations" && pass "project payments cannot deploy into namespace shop (Argo CD: $(echo "$msg" | cut -c1-90))" || fail "cross-namespace Application was not refused: '$msg'"
msg="$(probe_app probe-repo payments payments "https://example.invalid/evil.git")"
echo "$msg" | grep -q "not permitted in project" && pass "project payments cannot use another repository" || fail "foreign repository was not refused: '$msg'"
msg="$(probe_app probe-default default payments "$REPO_URL_NEW")"
echo "$msg" | grep -q "not permitted in project" && pass "the locked default project accepts nothing" || fail "default project was not locked: '$msg'"
kc -n argocd delete application probe-ns probe-repo probe-default --wait=false >/dev/null 2>&1 || true

# ---------- 11. release and rollback by git ----------
cd "$S"
VF=gitops/env/non-prod/payments/checkout/values.yaml
python3 -I scripts/bump_image_tag.py "$VF" "$IMG_TAG_2" >/dev/null || fail "bump_image_tag.py"
# the harness image tags are not the committed ones, so the committed-only script is not run on this copy: only the tag line may change
git diff --stat | grep -q "1 file changed, 1 insertion(+), 1 deletion(-)" && pass "the release changes exactly one line of one file" || fail "bump changed more than one line"
git commit -qam "release: payments/checkout $IMG_TAG_2" && git push -q origin main
RELEASE_SHA="$(git rev-parse HEAD)"
refresh payments-checkout
wait_for "after the release commit the deployment runs $IMG_TAG_2" 300 sh -c "kubectl -n payments get deploy checkout -o jsonpath='{.spec.template.spec.containers[0].image}' | grep -q ':$IMG_TAG_2\$' && [ \"\$(kubectl -n argocd get application payments-checkout -o jsonpath='{.status.sync.status}/{.status.health.status}')\" = Synced/Healthy ]"
git revert --no-edit "$RELEASE_SHA" >/dev/null && git push -q origin main
refresh payments-checkout
wait_for "after git revert the deployment is back on $IMG_TAG_1 and Healthy" 300 sh -c "kubectl -n payments get deploy checkout -o jsonpath='{.spec.template.spec.containers[0].image}' | grep -q ':$IMG_TAG_1\$' && [ \"\$(kubectl -n argocd get application payments-checkout -o jsonpath='{.status.sync.status}/{.status.health.status}')\" = Synced/Healthy ]"
eq "the other team's app was untouched by the release and rollback" "$(kc -n shop get deploy storefront -o jsonpath='{.spec.template.spec.containers[0].image}')" "${REG_NEW}podinfo:$IMG_TAG_1"

# ---------- 12. self-heal: a manual change is reverted by Argo CD ----------
kc -n payments patch deploy checkout --type=json -p '[{"op":"replace","path":"/spec/revisionHistoryLimit","value":99}]' >/dev/null
wait_for "Argo CD self-heals a manual edit of the Deployment" 180 sh -c "[ \"\$(kubectl -n payments get deploy checkout -o jsonpath='{.spec.revisionHistoryLimit}')\" = 5 ]"

echo
echo "ALL $(wc -l <"$W/passes" | tr -d ' ') CHECKS PASSED (kind, Argo CD $ARGOCD_CHART_VERSION, Kyverno $KYVERNO_CHART_VERSION, External Secrets $ESO_CHART_VERSION)"
echo "NOT covered: EKS (Pod Identity, VPC CNI, add-ons), real SSM/Secrets Manager, controller role scope, image build/ECR push, the release PR, SSO/UI."
