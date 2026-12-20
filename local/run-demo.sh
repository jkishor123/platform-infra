#!/usr/bin/env bash
# OPTIONAL, developer-run end-to-end harness for the kind demo (ADRs 0018, 0019). NEVER run in CI (pulls images, needs Docker, about 8-10 GB of
# Docker memory and 15-25 minutes). Local only: Docker + kind. No AWS, no credentials.
#   bootstrap (cluster, git server, Argo CD, Kyverno, External Secrets, platform app-of-apps) -> build and load the two apps -> Argo CD installs
#   the observability stack -> traffic -> assertions on Prometheus, Loki, Grafana, NetworkPolicy and Argo CD health -> the Git demo flow
#   (platform change, release, bad commits refused, rollbacks).
# Prints PASS/FAIL counts and exits non-zero on any failure. Always deletes the cluster IT created (an EXIT trap); a cluster that already
# existed is refused unless REUSE_CLUSTER=1, and a reused cluster is never deleted. KEEP_CLUSTER=1 keeps a cluster this run created.
set -uo pipefail
. "$(cd "$(dirname "$0")" && pwd)/lib/kind-common.sh"
PASS_FILE="$(mktemp)"; export PASS_FILE
PIDS=""; CREATED=0; RC=1
pf() { kubectl -n "$1" port-forward "svc/$2" "$3:$4" >/dev/null 2>&1 & PIDS="$PIDS $!"; }
summary() {
  local p; p="$(wc -l <"$PASS_FILE" | tr -d ' ')"
  [ "$RC" = 0 ] && echo "RESULT: PASS ($p checks passed, 0 failed)" || echo "RESULT: FAIL ($p checks passed before the first failure; see FAIL above)"
}
cleanup() {
  RC_NOW=$?; [ "$RC" = 0 ] || RC="$RC_NOW"
  for p in $PIDS; do kill "$p" >/dev/null 2>&1 || true; wait "$p" 2>/dev/null || true; done
  summary
  if [ "$CREATED" = 1 ] && [ "${KEEP_CLUSTER:-0}" != 1 ]; then kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true; echo "cluster $CLUSTER deleted"
  elif [ "$CREATED" = 1 ]; then echo "KEEP_CLUSTER=1: leaving $CLUSTER (delete with: kind delete cluster --name $CLUSTER; kubeconfig $KUBECONFIG)"; fi
  rm -f "$PASS_FILE" || true
  exit "$RC"
}
trap cleanup EXIT
need_tools docker kind helm kubectl git python3 jq shasum curl
if cluster_exists; then
  [ "${REUSE_CLUSTER:-0}" = 1 ] || { echo "cluster $CLUSTER already exists; refusing to touch it (set REUSE_CLUSTER=1 to run on it, it will not be deleted)"; RC=2; exit 2; }
else CREATED=1; fi

"$ROOT/local/bootstrap-kind.sh" || { RC=1; exit 1; }
"$ROOT/local/build-apps.sh" || { RC=1; exit 1; }
for a in platform kube-prometheus-stack loki alloy payments-checkout shop-storefront; do refresh "$a"; done
all_apps_ok() { [ "$(kubectl -n argocd get applications --no-headers 2>/dev/null | grep -vc 'Synced *Healthy')" = 0 ] && [ "$(kubectl -n argocd get applications --no-headers | wc -l | tr -d ' ')" -ge 6 ]; }
wait_for "every Argo CD Application is Synced and Healthy (platform, 3 observability, 2 teams)" 900 all_apps_ok
eq "platform namespaces are not tenants: monitoring has no tenant label" "$(kubectl get ns monitoring -o jsonpath='{.metadata.labels.platform\.ztask\.com/tenant}')" ""

# ---- traffic ----
pf shop storefront 18080 80; pf monitoring kps-prometheus 19090 9090; pf monitoring loki 13100 3100; pf monitoring grafana 13000 80
sleep 5
wait_for "storefront /buy reaches checkout in-cluster (order placed)" 60 sh -c "curl -sf -m 5 localhost:18080/buy | jq -e '.order==\"placed\"'"
for _ in $(seq 1 60); do curl -s -m 5 localhost:18080/buy >/dev/null; done
pass "60 requests sent through shop to checkout"

# ---- Prometheus ----
promq() { curl -s -m 10 -G localhost:19090/api/v1/query --data-urlencode "query=$1"; }
wait_for "Prometheus: up==1 for checkout (payments) and storefront (shop)" 240 sh -c "[ \"\$(curl -s -m 10 -G localhost:19090/api/v1/query --data-urlencode 'query=count(up{namespace=~\"payments|shop\"} == 1)' | jq -r '.data.result[0].value[1]')\" = 2 ]"
wait_for "Prometheus: request counter for checkout /pay is > 0 after traffic" 180 sh -c "[ \"\$(curl -s -m 10 -G localhost:19090/api/v1/query --data-urlencode 'query=sum(http_requests_total{service=\"checkout\",path=\"/pay\"})' | jq -r '.data.result[0].value[1] // 0 | tonumber > 0')\" = true ]"
wait_for "Prometheus: latency histogram has samples (p95 query returns a value)" 120 sh -c "curl -s -m 10 -G localhost:19090/api/v1/query --data-urlencode 'query=histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{service=\"checkout\"}[5m])))' | jq -e '.data.result | length > 0'"
eq "the team label from the ServiceMonitor is on the series" "$(promq 'count(up{service="checkout",team="payments"})' | jq -r '.data.result[0].value[1]')" "1"

# ---- Loki (Alloy may be in a retry backoff after Loki starts, so allow time) ----
loki_lines() { curl -s -m 10 -G localhost:13100/loki/api/v1/query_range --data-urlencode "query=$1" --data-urlencode "limit=50" | jq -r '[.data.result[]?.values[]?] | length'; }
wait_for "Loki: {namespace=\"payments\", app=\"checkout\"} returns JSON log lines" 300 sh -c "[ \"\$(curl -s -m 10 -G localhost:13100/loki/api/v1/query_range --data-urlencode 'query={namespace=\"payments\", app=\"checkout\"} | json | path=\"/pay\"' --data-urlencode limit=50 | jq -r '[.data.result[]?.values[]?] | length')\" -gt 0 ]"
wait_for "Loki: shop logs carry team=shop" 120 sh -c "[ \"\$(curl -s -m 10 -G localhost:13100/loki/api/v1/query_range --data-urlencode 'query={team=\"shop\"}' --data-urlencode limit=5 | jq -r '[.data.result[]?.values[]?] | length')\" -gt 0 ]"

# ---- Grafana (admin password read from the cluster Secret, never from Git) ----
GPW="$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)"
gapi() { curl -s -m 10 -u "admin:$GPW" "localhost:13000$1"; }
wait_for "Grafana API answers with the generated admin password" 120 sh -c "curl -sf -m 10 -u 'admin:$GPW' localhost:13000/api/health"
DS="$(gapi /api/datasources | jq -r '[.[].type] | sort | join(",")')"
eq "Grafana datasources: Loki and Prometheus (Alertmanager is off)" "$DS" "loki,prometheus"
wait_for "Grafana lists the provisioned dashboard 'Service overview'" 120 sh -c "curl -s -m 10 -u 'admin:$GPW' 'localhost:13000/api/search?query=Service' | jq -e 'map(select(.uid==\"service-overview\")) | length == 1'"
eq "the dashboard has the 5 expected panels (rate, latency, logs ...)" "$(gapi /api/dashboards/uid/service-overview | jq -r '.dashboard.panels | length')" "5"
eq "unauthenticated Grafana access is refused" "$(curl -s -o /dev/null -w '%{http_code}' -m 10 localhost:13000/api/datasources)" "401"

# ---- NetworkPolicy: only the monitoring namespace's Prometheus pod may reach a team pod from outside the team namespaces (with a positive control) ----
probe() { # <pod-name> <labels>: wget checkout's /healthz from a pod in the monitoring namespace; wait for Succeeded or Failed
  kubectl -n monitoring delete pod "$1" --ignore-not-found >/dev/null 2>&1
  kubectl -n monitoring run "$1" --image=busybox:1.37.0 --restart=Never --labels="$2" --command -- wget -T 4 -qO- http://checkout.payments.svc.cluster.local/healthz >/dev/null 2>&1
  wait_for "NetworkPolicy probe pod $1 finished" 120 sh -c "p=\$(kubectl -n monitoring get pod $1 -o jsonpath='{.status.phase}'); [ \"\$p\" = Succeeded ] || [ \"\$p\" = Failed ]"
}
probe nettest-ok "app.kubernetes.io/name=prometheus"
eq "control: a pod labelled like Prometheus in monitoring reaches checkout (the allow rule works)" "$(kubectl -n monitoring get pod nettest-ok -o jsonpath='{.status.phase}')" "Succeeded"
probe nettest-denied "team=platform"
eq "a different pod in monitoring is blocked from checkout by the chart NetworkPolicy" "$(kubectl -n monitoring get pod nettest-denied -o jsonpath='{.status.phase}')" "Failed"
kubectl -n monitoring delete pod nettest-ok nettest-denied --ignore-not-found >/dev/null 2>&1

# ---- Git demo flow ----
"$ROOT/local/demo-flow.sh" || { RC=1; exit 1; }
wait_for "after the demo flow every Argo CD Application is Synced and Healthy again" 300 all_apps_ok
RC=0
