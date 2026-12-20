#!/usr/bin/env bash
# The release / refusal / rollback demo on the kind cluster (ADR 0018, 0020), driven only through Git (the in-cluster Gitea), each change pushed
# AS the user who owns the repository: platform-user for platform-infra, payments-user for payments-deploy:
#   0. a platform change (a pod quota) in platform-infra gitops/platform is applied by the `platform` Application, then reverted
#   1. release: scripts/bump_image_tag.py changes one line of payments-deploy/checkout/values.yaml, commit, Argo CD rolls it out
#   2. bad commit A: image tag `latest` -> the chart's values schema refuses to render; nothing is rolled out
#   3. `git revert` A -> Synced/Healthy again
#   4. bad commit B: a foreign image registry (in the platform-owned kind values) -> Argo CD syncs, Kyverno refuses the pod; the running version stays
#   5. `git revert` B, then `git revert` of the release -> the cluster is back on the original tag
# Needs: local/bootstrap-kind.sh and local/build-apps.sh done and both apps Synced/Healthy. Leaves the repository tree as it found it.
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/lib/kind-common.sh"
need_tools kubectl git python3 curl
PASS_FILE="${PASS_FILE:-$(mktemp)}"; export PASS_FILE
W="$(mktemp -d)"; trap 'gitea_pf_stop; rm -rf "$W" || true' EXIT
gitea_pf_start
git_as platform-user clone -q "$GITEA_URL/$GITEA_ORG/platform-infra.git" "$W/plat" || fail "clone platform-infra as platform-user"
git_as payments-user clone -q "$GITEA_URL/$GITEA_ORG/payments-deploy.git" "$W/pay" || fail "clone payments-deploy as payments-user"
START_PLAT="$(git -C "$W/plat" rev-parse HEAD)"; START_PAY="$(git -C "$W/pay" rev-parse HEAD)"
APP=payments-checkout; VF=checkout/values.yaml; KV=local/kind/values/payments/checkout.yaml   # VF in payments-deploy, KV in platform-infra
img() { kubectl -n payments get deploy checkout -o jsonpath='{.spec.template.spec.containers[0].image}'; }
synced_healthy() { [ "$(app_state "$APP")" = Synced/Healthy ]; }
converged_on() { # <tag>: Synced/Healthy and the Deployment (fully rolled out) runs this tag
  refresh "$APP"; [ "$(img)" = "kind.local/payments/checkout:$1" ] && synced_healthy \
    && [ "$(kubectl -n payments get deploy checkout -o jsonpath='{.status.updatedReplicas}/{.status.readyReplicas}/{.status.replicas}')" = "1/1/1" ]
}
# commit_push <plat|pay> <message>: commit the working changes in that clone and push main as the repository's owner; prints the commit sha
commit_push() {
  local which="$1" user; case "$1" in plat) user=platform-user;; pay) user=payments-user;; esac
  ( cd "$W/$which" && git commit -qam "$2" && git_as "$user" push -q origin main && git rev-parse HEAD )
}
# revert_push <plat|pay> <sha>
revert_push() {
  local which="$1" user; case "$1" in plat) user=platform-user;; pay) user=payments-user;; esac
  ( cd "$W/$which" && git revert --no-edit "$2" >/dev/null && git_as "$user" push -q origin main )
}

synced_healthy || fail "precondition: $APP must be Synced/Healthy before the demo flow (got $(app_state "$APP"))"
OLD="$(python3 -I -c 'import re,sys;print(re.search(r"tag:\s*\"?([^\"\s#]+)",open(sys.argv[1]).read()).group(1))' "$W/pay/$VF")"
NEW="$(python3 -I -c 'import sys;a=sys.argv[1].split(".");a[-1]=str(int(a[-1])+1);print(".".join(a))' "$OLD")"
eq "start: checkout runs $OLD" "$(img)" "kind.local/payments/checkout:$OLD"

# 0. a PLATFORM change through Git (the app-of-apps closes "applied by hand"): the payments pod quota in gitops/platform/tenants
QV="$W/plat/gitops/platform/tenants/payments.yaml"
quota() { kubectl -n payments get resourcequota default -o jsonpath='{.spec.hard.pods}'; }
Q0="$(quota)"
sed -i.bak "s/pods: \"$Q0\"/pods: \"$((Q0 + 1))\"/" "$QV" && rm -f "$QV.bak"
QSHA="$(commit_push plat "platform: payments pod quota $((Q0 + 1))")"
refresh platform
wait_for "platform change in Git (pod quota $((Q0 + 1))) is applied by the platform Application, not by hand" 180 sh -c "kubectl -n argocd annotate application platform argocd.argoproj.io/refresh=hard --overwrite >/dev/null; [ \"\$(kubectl -n payments get resourcequota default -o jsonpath='{.spec.hard.pods}')\" = \"$((Q0 + 1))\" ]"
revert_push plat "$QSHA"
wait_for "reverting the platform change restores pod quota $Q0 (self-managed by Git)" 180 sh -c "kubectl -n argocd annotate application platform argocd.argoproj.io/refresh=hard --overwrite >/dev/null; [ \"\$(kubectl -n payments get resourcequota default -o jsonpath='{.spec.hard.pods}')\" = \"$Q0\" ]"

# 1. release
( cd "$W/pay" && python3 -I "$ROOT/scripts/bump_image_tag.py" "$VF" "$NEW" >/dev/null ) || fail "bump_image_tag.py"
eq "the release changes exactly one line of one file in payments-deploy" "$(git -C "$W/pay" diff --numstat | awk '{print $1"+"$2}' | tr '\n' ' ')" "1+1 "
REL="$(commit_push pay "release: payments/checkout $NEW")"
wait_for "release: checkout rolled out $NEW, Synced and Healthy" 240 converged_on "$NEW"

# 2. bad commit A: latest tag
sed -i.bak "s/tag: \".*\"/tag: \"latest\"/" "$W/pay/$VF" && rm -f "$W/pay/$VF.bak"
BADA="$(commit_push pay "BAD: payments/checkout latest")"
refresh "$APP"
refused_a() { refresh "$APP"; kubectl -n argocd get application "$APP" -o json | grep -qE "ComparisonError|values don't meet the specifications|latest" && [ "$(img)" = "kind.local/payments/checkout:$NEW" ]; }
wait_for "bad commit A (tag latest) is refused by the chart schema and not rolled out; $NEW keeps running" 120 refused_a
cond="$(kubectl -n argocd get application "$APP" -o jsonpath='{.status.conditions[*].type}')"
case "$cond" in *ComparisonError*) pass "Argo CD reports ComparisonError for the bad commit";; *) fail "no ComparisonError condition (got '$cond')";; esac
revert_push pay "$BADA"
wait_for "revert of A: Synced/Healthy on $NEW again" 180 converged_on "$NEW"

# 3. bad commit B: foreign registry (valid chart values, so Argo CD syncs and Kyverno must refuse the pod)
sed -i.bak "s#repository: .*#repository: docker.io/library/busybox#" "$W/plat/$KV" && rm -f "$W/plat/$KV.bak"
BADB="$(commit_push plat "BAD: payments/checkout foreign registry (kind values, platform-owned)")"
# Kyverno autogen covers Deployments, so the admission webhook refuses the Deployment update itself: Argo CD's sync fails and the old ReplicaSet keeps serving
refused_b() { refresh "$APP"; kubectl -n argocd get application "$APP" -o jsonpath='{.status.operationState.message}' | grep -q "restrict-image-registries" && [ "$(img)" = "kind.local/payments/checkout:$NEW" ]; }
wait_for "bad commit B (foreign registry): Kyverno admission refuses it, $NEW keeps running" 180 refused_b
eq "while B is refused the previous pod still serves ($NEW, 1 ready)" "$(kubectl -n payments get deploy checkout -o jsonpath='{.status.readyReplicas}')" "1"
revert_push plat "$BADB"
wait_for "revert of B: Synced/Healthy on $NEW again" 240 converged_on "$NEW"

# 4. roll the release back by git revert
revert_push pay "$REL"
wait_for "rollback: git revert of the release returns checkout to $OLD, Synced and Healthy" 600 converged_on "$OLD"
git -C "$W/plat" diff --quiet "$START_PLAT" HEAD && git -C "$W/pay" diff --quiet "$START_PAY" HEAD && pass "both repository trees equal their start state after the reverts" || fail "a tree differs from its start state after the reverts"
echo "demo-flow: $(wc -l <"$PASS_FILE" | tr -d ' ') checks passed"
