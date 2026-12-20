# Assertion sections of local/run-access.sh (sourced). Uses kind-common.sh helpers: pass/fail/eq/wait_for, git_as, gitea_api, GITEA_URL.
# shellcheck shell=bash

rejects() { # <description> <command...>: the command must exit non-zero (its output is kept in $W/last.err for the kind of rejection)
  local d="$1"; shift
  if "$@" >"$W/last.out" 2>"$W/last.err"; then fail "$d (it was ALLOWED)"; else pass "$d ($(tr '\n' ' ' <"$W/last.err" | grep -oE 'error: [^ ]+ [^ ]+ [^ ]+ [^ ]+|403|404|denied|not allowed[^.]*|protected branch[^.]*|Authentication failed|not found' | head -1))"; fi
}
accepts() { local d="$1"; shift; "$@" >"$W/last.out" 2>"$W/last.err" && pass "$d" || { cat "$W/last.err" | head -5; fail "$d (it was REFUSED)"; }; }
clone_as() { rm -rf "$W/$3"; git_as "$1" clone -q "$GITEA_URL/$GITEA_ORG/$2.git" "$W/$3" 2>"$W/last.err" || return 1; ( cd "$W/$3" && git checkout -q main ); }
push_as() { ( cd "$W/$3" && git_as "$1" push -q "$GITEA_URL/$GITEA_ORG/$2.git" "$4" ); }   # <user> <repo> <clonedir> <refspec>
commit_in() { ( cd "$W/$1" && echo "$2" >"$3" && git add -A && git -c user.name=probe -c user.email=probe@example.invalid commit -q -m "$4" ); }

section_a() {
  info "A. repository permissions (Gitea, real pushes)"
  # a user can read and write its own repository
  accepts "payments-user clones payments-deploy" clone_as payments-user payments-deploy pay
  commit_in pay "probe" .access-probe "access probe (branch)"
  accepts "payments-user pushes a branch to payments-deploy" push_as payments-user payments-deploy pay "HEAD:refs/heads/access-probe"
  accepts "payments-user deletes that branch again" push_as payments-user payments-deploy pay ":refs/heads/access-probe"
  accepts "shop-user clones shop-deploy" clone_as shop-user shop-deploy shp
  commit_in shp "probe" .access-probe "access probe (branch)"
  accepts "shop-user pushes a branch to shop-deploy" push_as shop-user shop-deploy shp "HEAD:refs/heads/access-probe"
  accepts "shop-user deletes that branch again" push_as shop-user shop-deploy shp ":refs/heads/access-probe"
  # nobody can read or write another team's repository, or the platform repository
  rejects "payments-user cannot push to shop-deploy" push_as payments-user shop-deploy shp "HEAD:refs/heads/access-probe"
  rejects "shop-user cannot push to payments-deploy" push_as shop-user payments-deploy pay "HEAD:refs/heads/access-probe"
  rejects "payments-user cannot clone shop-deploy" clone_as payments-user shop-deploy x1
  rejects "shop-user cannot clone payments-deploy" clone_as shop-user payments-deploy x2
  accepts "platform-user clones platform-infra" clone_as platform-user platform-infra plat
  rejects "payments-user cannot push to platform-infra (branch)" push_as payments-user platform-infra plat "HEAD:refs/heads/access-probe"
  rejects "payments-user cannot push to platform-infra main" push_as payments-user platform-infra plat "HEAD:refs/heads/main"
  rejects "shop-user cannot push to platform-infra (branch)" push_as shop-user platform-infra plat "HEAD:refs/heads/access-probe"
  rejects "payments-user cannot clone platform-infra" clone_as payments-user platform-infra x3
  rejects "platform-user cannot push to payments-deploy" push_as platform-user payments-deploy pay "HEAD:refs/heads/access-probe"
  rejects "platform-user cannot push to shop-deploy" push_as platform-user shop-deploy shp "HEAD:refs/heads/access-probe"
  # the API agrees: another team's repository does not exist for a team user
  eq "payments-user: GET shop-deploy over the API is 404" "$(gitea_api payments-user GET "/repos/$GITEA_ORG/shop-deploy" | tail -1)" 404
  eq "payments-user: GET platform-infra over the API is 404" "$(gitea_api payments-user GET "/repos/$GITEA_ORG/platform-infra" | tail -1)" 404
  eq "payments-user: GET its own repository is 200" "$(gitea_api payments-user GET "/repos/$GITEA_ORG/payments-deploy" | tail -1)" 200
  eq "payments-user cannot create a repository in the organization" "$(gitea_api payments-user POST "/orgs/$GITEA_ORG/repos" '{"name":"rogue","private":false}' | tail -1)" 403
  eq "payments-user cannot add a collaborator to shop-deploy" "$(gitea_api payments-user PUT "/repos/$GITEA_ORG/shop-deploy/collaborators/payments-user" '{"permission":"write"}' | tail -1)" 404
  # protected main of platform-infra: only platform-user may push it; a platform team writer who is not on the push list cannot
  accepts "platform-dev-user (platform team, write) pushes a branch to platform-infra" clone_as platform-dev-user platform-infra dev
  commit_in dev "probe" .access-probe "access probe (branch)"
  accepts "platform-dev-user pushes a feature branch" push_as platform-dev-user platform-infra dev "HEAD:refs/heads/access-probe"
  rejects "platform-dev-user cannot push platform-infra main (protected branch, not on the push list)" push_as platform-dev-user platform-infra dev "HEAD:refs/heads/main"
  accepts "platform-dev-user deletes the feature branch" push_as platform-dev-user platform-infra dev ":refs/heads/access-probe"
  commit_in plat "probe" local/kind/.access-probe "access probe (main)"
  accepts "platform-user pushes platform-infra main (on the push list)" push_as platform-user platform-infra plat "HEAD:refs/heads/main"
  ( cd "$W/plat" && git -c user.name=probe -c user.email=probe@example.invalid commit -q --amend -m "rewritten history" )
  rejects "platform-user cannot force-push platform-infra main (no force push)" push_as platform-user platform-infra plat "+HEAD:refs/heads/main"
  rejects "platform-user cannot delete platform-infra main" push_as platform-user platform-infra plat ":refs/heads/main"
  ( cd "$W/plat" && git reset -q --hard "HEAD@{1}" && git -c user.name=probe -c user.email=probe@example.invalid revert --no-edit HEAD >/dev/null )
  accepts "platform-user reverts the probe commit on main (tree restored)" push_as platform-user platform-infra plat "HEAD:refs/heads/main"
  # force push is refused on the team repositories too
  ( cd "$W/pay" && git reset -q --hard origin/main && git -c user.name=probe -c user.email=probe@example.invalid commit -q --amend -m "rewritten history" )
  rejects "payments-user cannot force-push payments-deploy main" push_as payments-user payments-deploy pay "+HEAD:refs/heads/main"
  # Argo CD's credentials are read-only and scoped to one repository
  accepts "argocd-payments-ro reads payments-deploy" git_as argocd-payments-ro ls-remote "$GITEA_URL/$GITEA_ORG/payments-deploy.git"
  rejects "argocd-payments-ro cannot read shop-deploy" git_as argocd-payments-ro ls-remote "$GITEA_URL/$GITEA_ORG/shop-deploy.git"
  rejects "argocd-payments-ro cannot read platform-infra" git_as argocd-payments-ro ls-remote "$GITEA_URL/$GITEA_ORG/platform-infra.git"
  rejects "argocd-payments-ro cannot push to payments-deploy" push_as argocd-payments-ro payments-deploy pay "origin/main:refs/heads/access-probe"
  accepts "argocd-platform-ro reads platform-infra" git_as argocd-platform-ro ls-remote "$GITEA_URL/$GITEA_ORG/platform-infra.git"
  rejects "argocd-platform-ro cannot push to platform-infra" push_as argocd-platform-ro platform-infra plat "HEAD:refs/heads/access-probe"
  # the setup is the desired state: running it again changes nothing (and it fails on an unexpected organization member)
  eq "re-running the Gitea setup finds no drift (0 changes, org members are exactly the admin and the 4 team users)" "$(python3 -I "$ROOT/local/gitea_setup.py" configure --url "$GITEA_URL" | tail -1)" "gitea setup: 0 change(s)"
}

# ---------------------------------------------------------------------------------------------------------------------------------------------
img_of() { kubectl -n "$1" get deploy "$2" -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null; }
gen_of() { kubectl -n "$1" get deploy "$2" -o jsonpath='{.metadata.generation}' 2>/dev/null; }
track_of() { kubectl -n "$1" get deploy "$2" -o jsonpath='{.metadata.annotations.argocd\.argoproj\.io/tracking-id}' 2>/dev/null; }
app_json() { kubectl -n argocd get application "$1" -o json 2>/dev/null; }
app_exists() { kubectl -n argocd get application "$1" >/dev/null 2>&1; }
app_gone() { ! app_exists "$1"; }
synced_healthy_app() { refresh "$1"; [ "$(app_state "$1")" = Synced/Healthy ]; }
push_main() { # <user> <repo> <clone-dir> <message>: commit everything in the clone and push main as that user
  ( cd "$W/$3" && git add -A && git -c user.name="$1" -c user.email="$1@example.invalid" commit -q -m "$4" && git_as "$1" push -q origin main && git rev-parse HEAD )
}

section_b() {
  info "B. deployment from the team's own repository only"
  clone_as payments-user payments-deploy payb || fail "clone payments-deploy"
  clone_as shop-user shop-deploy shopb || fail "clone shop-deploy"
  # B1. a release pushed by payments-user changes checkout and nothing of shop
  local old new sgen simg strack srev
  sgen="$(gen_of shop storefront)"; simg="$(img_of shop storefront)"; strack="$(track_of shop storefront)"; srev="$(app_json shop-storefront | jq -r '.status.sync.revisions[1]')"
  old="$(python3 -I -c 'import re,sys;print(re.search(r"tag:\s*\"?([^\"\s#]+)",open(sys.argv[1]).read()).group(1))' "$W/payb/checkout/values.yaml")"
  new="$(python3 -I -c 'import sys;a=sys.argv[1].split(".");a[-1]=str(int(a[-1])+1);print(".".join(a))' "$old")"
  ( cd "$W/payb" && python3 -I "$ROOT/scripts/bump_image_tag.py" checkout/values.yaml "$new" >/dev/null ) || fail "bump_image_tag.py"
  local rel; rel="$(push_main payments-user payments-deploy payb "release: payments/checkout $new")" || fail "payments-user push to payments-deploy main"
  pass "payments-user pushes a release commit to payments-deploy main (allowed)"
  conv() { refresh payments-checkout; [ "$(img_of payments checkout)" = "kind.local/payments/checkout:$1" ] && [ "$(app_state payments-checkout)" = Synced/Healthy ] && [ "$(kubectl -n payments get deploy checkout -o jsonpath='{.status.updatedReplicas}/{.status.readyReplicas}/{.status.replicas}')" = 1/1/1 ]; }
  wait_for "Argo CD rolled checkout out to $new from payments-deploy" 300 conv "$new"
  eq "shop is unaffected: storefront image unchanged" "$(img_of shop storefront)" "$simg"
  eq "shop is unaffected: storefront Deployment generation unchanged" "$(gen_of shop storefront)" "$sgen"
  eq "shop is unaffected: shop-storefront still tracks the same shop-deploy revision (the platform-infra chart revision may move, it is shared)" "$(app_json shop-storefront | jq -r '.status.sync.revisions[1]')" "$srev"
  eq "the Applications are still exactly the platform ones plus checkout and storefront" "$(kubectl -n argocd get applications -o name | sort | tr '\n' ' ')" "application.argoproj.io/alloy application.argoproj.io/kube-prometheus-stack application.argoproj.io/loki application.argoproj.io/payments-checkout application.argoproj.io/platform application.argoproj.io/shop-storefront "
  ( cd "$W/payb" && git revert --no-edit "$rel" >/dev/null && git_as payments-user push -q origin main ) || fail "revert the release"
  wait_for "git revert of the release returns checkout to $old" 420 conv "$old"

  # B2. a folder named like ANOTHER team's service, in each repository, plus a manifest the team hopes Argo CD will apply
  mkdir -p "$W/payb/storefront" "$W/payb/rogue" "$W/shopb/checkout"
  cat >"$W/payb/storefront/values.yaml" <<'YAML'
team: shop            # a team file claiming another team: it must change nothing
service: storefront
environment: sandbox
image: {repository: kind.local/shop/storefront, tag: "2.4.1"}
replicaCount: 1
autoscaling: {enabled: false}
YAML
  cat >"$W/payb/rogue/application.yaml" <<'YAML'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: rogue-takeover, namespace: argocd}
spec:
  project: platform
  source: {repoURL: "http://gitea-http.gitea.svc.cluster.local:3000/zeal/platform-infra.git", path: gitops/platform, targetRevision: main}
  destination: {server: https://kubernetes.default.svc, namespace: argocd}
YAML
  cat >"$W/shopb/checkout/values.yaml" <<'YAML'
team: payments        # claims the payments team: must change nothing in payments
service: checkout
environment: sandbox
image: {repository: kind.local/payments/checkout, tag: "1.0.0"}
replicaCount: 1
autoscaling: {enabled: false}
YAML
  local pgen pimg ptrack; pgen="$(gen_of payments checkout)"; pimg="$(img_of payments checkout)"; ptrack="$(track_of payments checkout)"; sgen="$(gen_of shop storefront)"; strack="$(track_of shop storefront)"
  local c1 c2; c1="$(push_main payments-user payments-deploy payb "probe: folders named like shop's service, and a manifest")" || fail "push probe folders (payments)"
  c2="$(push_main shop-user shop-deploy shopb "probe: a folder named like payments' service")" || fail "push probe folder (shop)"
  wait_for "payments-storefront (a folder named storefront in payments-deploy) exists and is Synced/Healthy" 300 synced_healthy_app payments-storefront
  wait_for "shop-checkout (a folder named checkout in shop-deploy) exists and is Synced/Healthy" 300 synced_healthy_app shop-checkout
  eq "payments-storefront is in project payments" "$(app_json payments-storefront | jq -r .spec.project)" payments
  eq "payments-storefront deploys into namespace payments" "$(app_json payments-storefront | jq -r .spec.destination.namespace)" payments
  eq "payments-storefront reads values from payments-deploy" "$(app_json payments-storefront | jq -r '.spec.sources[] | select(.ref=="values") | .repoURL')" "http://gitea-http.gitea.svc.cluster.local:3000/zeal/payments-deploy.git"
  eq "every object of payments-storefront is in namespace payments" "$(app_json payments-storefront | jq -r '[.status.resources[].namespace] | unique | join(",")')" payments
  eq "the Deployment named storefront in payments is tracked by payments-storefront" "$(track_of payments storefront | cut -d: -f1)" payments-storefront
  eq "shop's own storefront is untouched (still tracked by shop-storefront)" "$(track_of shop storefront | cut -d: -f1)" shop-storefront
  eq "shop's storefront Deployment generation did not change" "$(gen_of shop storefront)" "$sgen"
  eq "shop-checkout is in project shop and namespace shop" "$(app_json shop-checkout | jq -r '.spec.project + "/" + .spec.destination.namespace')" shop/shop
  eq "every object of shop-checkout is in namespace shop" "$(app_json shop-checkout | jq -r '[.status.resources[].namespace] | unique | join(",")')" shop
  eq "payments' real checkout is untouched (image, generation, tracking)" "$(img_of payments checkout)/$(gen_of payments checkout)/$(track_of payments checkout)" "$pimg/$pgen/$ptrack"
  # the manifest in rogue/ is never applied: only <folder>/values.yaml is read, and a folder without values.yaml cannot even render
  wait_for "payments-rogue (a folder with only a manifest) exists" 120 app_exists payments-rogue
  eq "payments-rogue is in project payments" "$(app_json payments-rogue | jq -r .spec.project)" payments
  sleep 20
  eq "the Application the team tried to smuggle in (rogue-takeover) does not exist" "$(kubectl -n argocd get applications -o name | grep -c rogue-takeover || true)" 0
  eq "payments-rogue renders nothing (values.yaml is missing, so it reports an error)" "$(app_json payments-rogue | jq -r '[.status.conditions[]?.type] | join(",")' | grep -c ComparisonError)" 1
  eq "payments-rogue owns no cluster object" "$(app_json payments-rogue | jq -r '[.status.resources[]?] | length')" 0
  # cleanup: remove the probe folders; the Applications and (through the ApplicationSet's resources finalizer) the workloads they created go away
  ( cd "$W/payb" && git rm -rq storefront rogue && git -c user.name=payments-user -c user.email=p@example.invalid commit -q -m "probe: remove folders" && git_as payments-user push -q origin main ) || fail "remove payments probe folders"
  ( cd "$W/shopb" && git rm -rq checkout && git -c user.name=shop-user -c user.email=s@example.invalid commit -q -m "probe: remove folder" && git_as shop-user push -q origin main ) || fail "remove shop probe folder"
  refresh payments-storefront; refresh shop-checkout
  wait_for "payments-storefront disappears when its folder is removed from payments-deploy" 360 app_gone payments-storefront
  wait_for "shop-checkout disappears when its folder is removed from shop-deploy" 360 app_gone shop-checkout
  wait_for "payments-rogue disappears with its folder" 240 app_gone payments-rogue
  eq "removing a folder removes the Application AND its workload (the ApplicationSet controller adds the resources finalizer)" "$(kubectl -n payments get deploy storefront -o name 2>/dev/null)" ""
  eq "after cleanup shop still has only its own storefront Deployment" "$(kubectl -n shop get deploy -o name | tr '\n' ' ')" "deployment.apps/storefront "
  eq "after cleanup payments still has only its own checkout Deployment" "$(kubectl -n payments get deploy -o name | tr '\n' ' ')" "deployment.apps/checkout "
}

section_c() {
  info "C. Argo CD refuses Applications that break the project rules (created with admin rights on purpose)"
  local g="http://gitea-http.gitea.svc.cluster.local:3000/zeal"
  probe_app() { # name project repoURL path namespace
    kubectl apply -f - >/dev/null <<YAML
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: $1, namespace: argocd}
spec:
  project: $2
  source: {repoURL: "$3", path: $4, targetRevision: main}
  destination: {server: https://kubernetes.default.svc, namespace: $5}
YAML
  }
  app_msg() { app_json "$1" | jq -r '[.status.conditions[]?.message] | join(" | ")'; }
  refused() { # <name> <regex>: the Application carries a condition message matching the regex
    refresh "$1"; app_msg "$1" | grep -qE "$2"
  }
  probe_app probe-cross-repo payments "$g/shop-deploy.git" . payments
  probe_app probe-reverse shop "$g/payments-deploy.git" . shop
  probe_app probe-unlisted payments "$g/rogue.git" . payments
  probe_app probe-evil payments "https://example.invalid/evil.git" . payments
  probe_app probe-ns payments "$g/payments-deploy.git" . shop
  probe_app probe-argocd-ns payments "$g/platform-infra.git" gitops/templates/service argocd
  probe_app probe-default default "$g/platform-infra.git" gitops/templates/service payments
  probe_app probe-platform-proj platform "$g/shop-deploy.git" . payments
  probe_app probe-control payments "$g/platform-infra.git" gitops/templates/service payments
  wait_for "an Application in project payments pointing at shop-deploy is refused (repo not permitted)" 90 refused probe-cross-repo "not permitted in project 'payments'"
  wait_for "an Application in project shop pointing at payments-deploy is refused (repo not permitted)" 90 refused probe-reverse "not permitted in project 'shop'"
  wait_for "an Application in project payments pointing at an unlisted repository in the same Gitea is refused" 90 refused probe-unlisted "not permitted in project 'payments'"
  wait_for "an Application in project payments pointing at an external repository is refused" 90 refused probe-evil "not permitted in project 'payments'"
  wait_for "an Application in project payments targeting namespace shop is refused (destination not permitted)" 90 refused probe-ns "do not match any of the allowed destinations in project 'payments'"
  wait_for "an Application in project payments targeting namespace argocd is refused (destination not permitted)" 90 refused probe-argocd-ns "do not match any of the allowed destinations in project 'payments'"
  wait_for "an Application in the locked default project is refused" 90 refused probe-default "not permitted in project 'default'"
  wait_for "the platform project refuses a team repository" 90 refused probe-platform-proj "not permitted in project 'platform'"
  refresh probe-control; sleep 10
  eq "control: a permitted Application (project payments, platform chart repo, namespace payments) carries no 'not permitted' message" "$(app_msg probe-control | grep -c 'not permitted\|do not match any of the allowed destinations' || true)" 0
  kubectl -n argocd delete application probe-cross-repo probe-reverse probe-unlisted probe-evil probe-ns probe-argocd-ns probe-default probe-platform-proj probe-control --wait=false >/dev/null 2>&1 || true
}

section_d() {
  info "D. Argo CD RBAC evaluated offline with the real argocd CLI ($(argocd version --client --short 2>/dev/null | head -1))"
  local pol="$W/policy.csv" kc="$W/dummy-kubeconfig" PYYAML=python3   # needs PyYAML: the repo's venv when present
  [ -x "$ROOT/.tools/venv/bin/python" ] && PYYAML="$ROOT/.tools/venv/bin/python"
  "$PYYAML" -I "$ROOT/scripts/argocd_rbac_policy.py" "$ROOT/gitops/platform/projects" >"$pol" || fail "build the RBAC policy from the AppProject roles"
  # the CLI wants a Kubernetes client object even with --policy-file; this one points at a dead address and is never used
  printf 'apiVersion: v1\nkind: Config\nclusters: [{name: x, cluster: {server: "https://127.0.0.1:9"}}]\ncontexts: [{name: x, context: {cluster: x, user: x}}]\ncurrent-context: x\nusers: [{name: x, user: {token: none}}]\n' >"$kc"
  can() { KUBECONFIG="$kc" argocd admin settings rbac can "$1" "$2" applications "$3" --policy-file "$pol" --use-builtin-policy=false 2>/dev/null | head -1; }
  eq "payments-team may get payments/checkout" "$(can payments-team get payments/checkout)" Yes
  eq "payments-team may sync payments/checkout" "$(can payments-team sync payments/checkout)" Yes
  eq "payments-team may NOT get shop/storefront" "$(can payments-team get shop/storefront)" No
  eq "payments-team may NOT sync shop/storefront" "$(can payments-team sync shop/storefront)" No
  eq "shop-team may get shop/storefront" "$(can shop-team get shop/storefront)" Yes
  eq "shop-team may sync shop/storefront" "$(can shop-team sync shop/storefront)" Yes
  eq "shop-team may NOT get payments/checkout" "$(can shop-team get payments/checkout)" No
  eq "shop-team may NOT sync payments/checkout" "$(can shop-team sync payments/checkout)" No
  eq "payments-team may NOT delete its own application (Git is the interface)" "$(can payments-team delete payments/checkout)" No
  eq "payments-team may NOT create an application" "$(can payments-team create payments/new)" No
  eq "payments-team may NOT override (set image) on its own application" "$(can payments-team override payments/checkout)" No
  eq "an unknown group has no rights" "$(can nobody get payments/checkout)" No
  eq "argocd-rbac-cm grants nothing by default (policy.default is empty)" "$(kubectl -n argocd get cm argocd-rbac-cm -o jsonpath='{.data.policy\.default}')" ""
  eq "teams cannot create Applications elsewhere (application.namespaces is empty)" "$(kubectl -n argocd get cm argocd-cmd-params-cm -o jsonpath='{.data.application\.namespaces}')" ""
}

section_e() {
  info "E. Argo CD's repository credentials and the Gitea NetworkPolicy"
  eq "exactly three repository credential Secrets exist, all in namespace argocd" "$(kubectl get secrets -A -l argocd.argoproj.io/secret-type=repository -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name} {end}')" "argocd/repo-payments-deploy argocd/repo-platform-infra argocd/repo-shop-deploy "
  eq "the payments credential is the read-only account for payments-deploy" "$(kubectl -n argocd get secret repo-payments-deploy -o go-template='{{.data.username | base64decode}}')" argocd-payments-ro
  eq "the shop credential is the read-only account for shop-deploy" "$(kubectl -n argocd get secret repo-shop-deploy -o go-template='{{.data.username | base64decode}}')" argocd-shop-ro
  eq "no credential Secret exists in a team namespace" "$(kubectl -n payments get secrets -o name; kubectl -n shop get secrets -o name)" "secret/checkout-config
secret/storefront-config"
  probe_gitea() { # <name> <namespace> <labels>: GET the Gitea health endpoint from a pod; waits for Succeeded or Failed
    kubectl -n "$2" delete pod "$1" --ignore-not-found >/dev/null 2>&1
    kubectl -n "$2" run "$1" --image=busybox:1.37.0 --restart=Never --labels="$3" --command -- wget -T 4 -qO- http://gitea-http.gitea.svc.cluster.local:3000/api/healthz >/dev/null 2>&1
    wait_for "probe pod $1 finished" 120 sh -c "p=\$(kubectl -n $2 get pod $1 -o jsonpath='{.status.phase}'); [ \"\$p\" = Succeeded ] || [ \"\$p\" = Failed ]"
  }
  probe_gitea gitea-ok argocd "app.kubernetes.io/name=argocd-repo-server"
  eq "control: a pod labelled like Argo CD's repo-server reaches Gitea (the allow rule works)" "$(kubectl -n argocd get pod gitea-ok -o jsonpath='{.status.phase}')" Succeeded
  probe_gitea gitea-argocd-other argocd "app=other"
  eq "another pod in the argocd namespace cannot reach Gitea" "$(kubectl -n argocd get pod gitea-argocd-other -o jsonpath='{.status.phase}')" Failed
  probe_gitea gitea-monitoring monitoring "app=other"
  eq "a pod in another namespace (monitoring) cannot reach Gitea" "$(kubectl -n monitoring get pod gitea-monitoring -o jsonpath='{.status.phase}')" Failed
  kubectl -n argocd delete pod gitea-ok gitea-argocd-other --ignore-not-found >/dev/null 2>&1; kubectl -n monitoring delete pod gitea-monitoring --ignore-not-found >/dev/null 2>&1
  kubectl -n gitea exec deploy/gitea -- getent hosts example.com >/dev/null 2>&1 && pass "control: Gitea can resolve DNS (the one egress rule works)" || fail "Gitea cannot resolve DNS"
  if kubectl -n gitea exec deploy/gitea -- wget -T 4 -qO- https://example.com >/dev/null 2>&1; then fail "Gitea reached the internet (egress is not restricted)"; else pass "Gitea cannot reach the internet (egress limited to DNS)"; fi
}

section_f() {
  info "F. what the old one-shot harness proved, on this cluster: secrets contract, Kyverno admission, self-heal"
  wait_for "the ExternalSecret in payments is Ready" 120 sh -c "[ \"\$(kubectl -n payments get externalsecret checkout-config -o jsonpath='{.status.conditions[?(@.type==\"Ready\")].status}')\" = True ]"
  eq "Secret checkout-config holds JOBS_QUEUE_URL read from /payments/checkout/sandbox/jobs/queue_url (fake store)" "$(kubectl -n payments get secret checkout-config -o jsonpath='{.data.JOBS_QUEUE_URL}' | base64 -d)" "https://sqs.example.invalid/jobs"
  eq "shop's secret holds its own bucket name" "$(kubectl -n shop get secret storefront-config -o jsonpath='{.data.MEDIA_BUCKET}' | base64 -d)" "shop-media"
  deny() { # <description> [any]: a manifest on stdin must be refused by server-side dry run (by Kyverno unless who=any)
    local d="$1" who="${2:-kyverno}" out; out="$(kubectl -n payments apply --dry-run=server -f - 2>&1 || true)"
    if [ "$who" = kyverno ]; then echo "$out" | grep -qi kyverno || fail "not denied by Kyverno: $d -> $out"; fi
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
  base_pod kind.local/payments/checkout:latest true | deny "a :latest tag"
  base_pod docker.io/library/busybox:1.36 true | deny "an image from another registry"
  base_pod kind.local/payments/checkout:1.0.0 false | deny "a container that may run as root (Pod Security Admission or Kyverno)" any
  base_pod kind.local/payments/checkout:1.0.0 true | sed 's/team: payments/foo: bar/' | deny "a pod without the team label"
  base_pod kind.local/payments/checkout:1.0.0 true | kubectl -n payments apply --dry-run=server -f - >/dev/null 2>&1 && pass "control: Kyverno admits a compliant pod" || fail "a compliant pod was refused"
  deny "an ExternalSecret that reads another team's path" <<'YAML'
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata: {name: steal, namespace: payments}
spec:
  secretStoreRef: {kind: ClusterSecretStore, name: aws-parameter-store}
  target: {name: steal}
  data:
    - {secretKey: K, remoteRef: {key: /shop/storefront/sandbox/orders/queue_url}}
YAML
  local want; want="$(kubectl -n payments get deploy checkout -o jsonpath='{.spec.revisionHistoryLimit}')"
  kubectl -n payments patch deploy checkout --type=json -p '[{"op":"replace","path":"/spec/revisionHistoryLimit","value":99}]' >/dev/null
  wait_for "Argo CD self-heals a manual edit of the Deployment (revisionHistoryLimit back to $want)" 180 sh -c "[ \"\$(kubectl -n payments get deploy checkout -o jsonpath='{.spec.revisionHistoryLimit}')\" = $want ]"
}
