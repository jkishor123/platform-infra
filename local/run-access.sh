#!/usr/bin/env bash
# OPTIONAL, developer-run harness for per-team repository access (ADR 0020). NEVER run in CI (pulls images, needs Docker, about 6-8 GB of Docker
# memory, 15-20 minutes). Local only: Docker + kind. No AWS, no GitHub, no real credentials.
# It builds the kind demo (local/bootstrap-kind.sh: Argo CD, Kyverno, External Secrets, Gitea, platform app-of-apps) on its OWN cluster
# (default `zeal-access`, override with DEMO_CLUSTER) and asserts, with real Git pushes and real Argo CD objects:
#   A. repository permissions (who can push where, protected main, read-only Argo CD tokens)
#   B. deployment (a team's push deploys only its own services; a folder named like another team's service stays in the team's namespace)
#   C. Argo CD refusals (an Application in project payments pointing at shop-deploy, at an unlisted repo, at another team's namespace)
#   D. Argo CD RBAC evaluated offline with the real `argocd` CLI (payments-team vs shop-team)
#   E. the Argo CD repository credentials are read-only and Gitea is reachable only from Argo CD's repo-server
#   F. what the retired one-shot harness proved (ExternalSecret contract, Kyverno admission, self-heal), now on this cluster
# Prints PASS/FAIL counts and exits non-zero on any failure. Deletes ONLY a cluster it created (EXIT trap); an existing cluster of that name is
# refused unless REUSE_CLUSTER=1 (and then never deleted). KEEP_CLUSTER=1 keeps a cluster this run created.
# Gitea models repository permissions; it is NOT GitHub (GitHub teams, rulesets, App credentials and SSO groups stay unproven, ADR 0020).
set -uo pipefail
export DEMO_CLUSTER="${DEMO_CLUSTER:-zeal-access}"
. "$(cd "$(dirname "$0")" && pwd)/lib/kind-common.sh"
PASS_FILE="$(mktemp)"; export PASS_FILE
W="$(mktemp -d)"; CREATED=0; RC=1
summary() {
  local p; p="$(wc -l <"$PASS_FILE" | tr -d ' ')"
  [ "$RC" = 0 ] && echo "RESULT: PASS ($p checks passed, 0 failed)" || echo "RESULT: FAIL ($p checks passed before the first failure; see FAIL above)"
}
cleanup() {
  RC_NOW=$?; [ "$RC" = 0 ] || RC="$RC_NOW"
  gitea_pf_stop
  summary
  if [ "$CREATED" = 1 ] && [ "${KEEP_CLUSTER:-0}" != 1 ]; then kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true; echo "cluster $CLUSTER deleted"
  elif [ "$CREATED" = 1 ]; then echo "KEEP_CLUSTER=1: leaving $CLUSTER (delete with: kind delete cluster --name $CLUSTER; kubeconfig $KUBECONFIG)"; fi
  rm -rf "$W" "$PASS_FILE" || true
  exit "$RC"
}
trap cleanup EXIT
need_tools docker kind helm kubectl git python3 jq shasum curl
if cluster_exists; then
  [ "${REUSE_CLUSTER:-0}" = 1 ] || { echo "cluster $CLUSTER already exists; refusing to touch it (set REUSE_CLUSTER=1 to run on it, it will not be deleted)"; RC=2; exit 2; }
else CREATED=1; fi

# SKIP_BOOTSTRAP=1 (with REUSE_CLUSTER=1): run only the assertions on a cluster that is already bootstrapped (inner loop while editing)
if [ "${SKIP_BOOTSTRAP:-0}" != 1 ]; then
  "$ROOT/local/bootstrap-kind.sh" || { RC=1; exit 1; }
  "$ROOT/local/build-apps.sh" || { RC=1; exit 1; }
fi
for a in platform kube-prometheus-stack loki alloy payments-checkout shop-storefront; do refresh "$a"; done
all_apps_ok() { [ "$(kubectl -n argocd get applications --no-headers 2>/dev/null | grep -vc 'Synced *Healthy')" = 0 ] && [ "$(kubectl -n argocd get applications --no-headers | wc -l | tr -d ' ')" -ge 6 ]; }
wait_for "every Argo CD Application is Synced and Healthy" 900 all_apps_ok
gitea_pf_start || { RC=1; exit 1; }
. "$ROOT/local/lib/access-sections.sh"
# SECTIONS="section_c section_d" runs only those (inner loop while editing); the default is all of them, in order
for s in ${SECTIONS:-section_a section_b section_c section_d section_e section_f}; do "$s" || { RC=1; exit 1; }; done
RC=0
