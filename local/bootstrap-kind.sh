#!/usr/bin/env bash
# Idempotent bootstrap of the local kind demo (ADR 0018). Run it again and it changes nothing.
#   1. kind cluster $CLUSTER (single control-plane node, local/kind/kind-config.yaml)
#   2. in-cluster Gitea (ADR 0020): org, per-team users, three repositories, per-repository permissions, read-only Argo CD credentials; seeded from this working tree
#   3. External Secrets, Kyverno, Argo CD from the pinned charts in gitops/versions.env (sha256 verified before install)
#   4. the platform layer: `kubectl apply -k local/kind/bootstrap` (platform project + root Application); Argo CD then applies local/kind/platform from Git (ADR 0018)
# Local only: Docker + kind, the network for images and chart archives. No AWS, no credentials. Never touches ~/.kube/config.
# Usage: local/bootstrap-kind.sh            (cluster stays up; delete with: kind delete cluster --name zeal-demo)
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/lib/kind-common.sh"
need_tools docker kind helm kubectl git python3 shasum curl
CHARTS="$STATE_DIR/charts"; mkdir -p "$CHARTS"
cleanup() { gitea_pf_stop; }; trap cleanup EXIT

# ---- charts: download once, verify sha256 every run ----
for c in "argo-cd|$ARGOCD_CHART_URL|$ARGOCD_CHART_SHA256" "kyverno|$KYVERNO_CHART_URL|$KYVERNO_CHART_SHA256" "external-secrets|$ESO_CHART_URL|$ESO_CHART_SHA256" \
         "kube-prometheus-stack|$KUBE_PROMETHEUS_STACK_CHART_URL|$KUBE_PROMETHEUS_STACK_CHART_SHA256" "loki|$LOKI_CHART_URL|$LOKI_CHART_SHA256" "alloy|$ALLOY_CHART_URL|$ALLOY_CHART_SHA256"; do
  IFS='|' read -r n u s <<<"$c"
  f="$(ls "$CHARTS"/"$n"-*.tgz 2>/dev/null | head -1 || true)"
  if [ -n "$f" ] && [ "$(shasum -a 256 "$f" | cut -d' ' -f1)" = "$s" ]; then pass "chart $n archive cached and sha256 matches gitops/versions.env"; else rm -f "$CHARTS"/"$n"-*.tgz; verify_chart "$n" "$u" "$s" "$CHARTS"; fi
done

# the observability charts are installed by Argo CD (not helm here); they are downloaded only to verify the digests in versions.env
# ---- cluster ----
if cluster_exists; then info "cluster $CLUSTER exists: reusing it"; kind export kubeconfig --name "$CLUSTER" --kubeconfig "$KUBECONFIG" >/dev/null
else kind create cluster --name "$CLUSTER" --config "$ROOT/local/kind/kind-config.yaml" --kubeconfig "$KUBECONFIG" --wait 180s >/dev/null 2>&1 || fail "kind create cluster"; pass "kind cluster $CLUSTER created"; fi
eq "kubectl talks to the demo cluster only" "$(kubectl config current-context)" "kind-$CLUSTER"

# load_image <name:tag>: load a locally built image into the node unless it is already there
load_image() {
  if docker exec "$CLUSTER-control-plane" crictl inspecti "$1" >/dev/null 2>&1 || docker exec "$CLUSTER-control-plane" crictl inspecti "docker.io/$1" >/dev/null 2>&1; then info "image $1 already on the node"
  else kind load docker-image "$1" --name "$CLUSTER" >/dev/null 2>&1 || fail "kind load $1"; pass "image $1 loaded into $CLUSTER"; fi
}

# ---- platform components (helm release is skipped when already deployed at the pinned chart version) ----
helm_release() { # name chart-archive namespace extra-args...
  local name="$1" archive="$2" ns="$3"; shift 3
  local want; want="$(basename "$archive" .tgz)"
  local have; have="$(helm list -n "$ns" -f "^$name\$" -o json 2>/dev/null | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d[0]["status"]+" "+d[0]["chart"] if d else "")' 2>/dev/null || true)"
  if [ "$have" = "deployed $want" ]; then info "$name already deployed ($want): unchanged"; return 0; fi
  kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  helm upgrade --install "$name" "$archive" -n "$ns" "$@" --wait --timeout 8m >/dev/null 2>&1 || fail "helm install $name"
  pass "$name installed ($want)"
}
helm_release external-secrets "$(ls "$CHARTS"/external-secrets-*.tgz)" external-secrets
helm_release kyverno "$(ls "$CHARTS"/kyverno-*.tgz)" kyverno
helm_release argocd "$(ls "$CHARTS"/argo-cd-*.tgz)" argocd -f "$ROOT/gitops/platform/argocd/values.yaml" --set 'configs.cm.timeout\.reconciliation=30s' --set dex.enabled=false

# ---- in-cluster Gitea (ADR 0020): generated credentials live only in cluster Secrets ----
kubectl create namespace gitea --dry-run=client -o yaml | kubectl apply -f - >/dev/null
python3 -I "$ROOT/local/gitea_setup.py" secrets
kubectl apply -f "$ROOT/local/kind/gitea/gitea.yaml" >/dev/null
wait_for "Gitea is Available" 300 kubectl -n gitea wait --for=condition=Available deployment/gitea --timeout=5s
gitea_pf_start
python3 -I "$ROOT/local/gitea_setup.py" configure --url "$GITEA_URL" || fail "gitea setup"
gitea_pf_stop
pass "Gitea configured (org, users, repositories, permissions, Argo CD read-only credentials)"
"$ROOT/local/seed-gitserver.sh"

# ---- secrets that never live in Git: the Grafana admin password (generated once, stored only in the cluster) ----
kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f - >/dev/null
if kubectl -n monitoring get secret grafana-admin >/dev/null 2>&1; then info "secret monitoring/grafana-admin exists: unchanged"
else kubectl -n monitoring create secret generic grafana-admin --from-literal=admin-user=admin --from-literal="admin-password=$(python3 -c 'import secrets;print(secrets.token_urlsafe(24))')" >/dev/null && pass "secret monitoring/grafana-admin generated (read it with kubectl; it is not in Git)"; fi

# ---- the platform layer ----
wait_for "Kyverno and External Secrets CRDs are served" 120 kubectl get crd validatingpolicies.policies.kyverno.io clustersecretstores.external-secrets.io
ok=0; for _ in 1 2 3 4 5 6; do kubectl apply -k "$ROOT/local/kind/bootstrap" >"$STATE_DIR/apply.log" 2>&1 && { ok=1; break; }; sleep 10; done
[ "$ok" = 1 ] || { cat "$STATE_DIR/apply.log"; fail "kubectl apply -k local/kind/bootstrap"; }
pass "platform project and root Application applied (the only objects applied by hand)"
wait_for "Argo CD server is Available" 180 kubectl -n argocd wait --for=condition=Available deployment/argocd-server --timeout=5s
wait_for "the platform Application is Synced and Healthy (Argo CD applies local/kind/platform from Git)" 300 sh -c "kubectl -n argocd annotate application platform argocd.argoproj.io/refresh=hard --overwrite >/dev/null; [ \"\$(kubectl -n argocd get application platform -o jsonpath='{.status.sync.status}/{.status.health.status}')\" = Synced/Healthy ]"
echo "bootstrap done: KUBECONFIG=$KUBECONFIG"
