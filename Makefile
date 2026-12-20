# Phase 1 quality gates. Same commands will run in GitHub Actions (Phase 2).
SHELL := /bin/bash
TFLINT     ?= $(CURDIR)/.tools/bin/tflint
CHECKOV    ?= $(CURDIR)/.tools/venv/bin/checkov
ACTIONLINT ?= $(CURDIR)/.tools/bin/actionlint
ZIZMOR     ?= $(CURDIR)/.tools/venv/bin/zizmor
TFDOCS     ?= $(CURDIR)/.tools/bin/terraform-docs
HELM       ?= helm
KUBECONFORM ?= kubeconform
KYVERNO    ?= $(CURDIR)/.tools/bin/kyverno
PYTHON     ?= $(CURDIR)/.tools/venv/bin/python   # needs parliament (CI passes PYTHON=python)
export TF_PLUGIN_CACHE_DIR := $(CURDIR)/.tools/plugin-cache
# SAFETY: the gate must never reach real AWS. Dummy credentials, no shared credentials file/profile, and a dead endpoint, so an
# unmocked provider alias in a `terraform test` fails loudly instead of using ~/.aws (this happened once in 3d).
unexport AWS_PROFILE AWS_SESSION_TOKEN AWS_SECURITY_TOKEN
export AWS_ACCESS_KEY_ID := test
export AWS_SECRET_ACCESS_KEY := test
export AWS_SHARED_CREDENTIALS_FILE := /dev/null
export AWS_CONFIG_FILE := /dev/null
export AWS_EC2_METADATA_DISABLED := true
export AWS_ENDPOINT_URL := http://127.0.0.1:9

MODULES := modules/org/ou modules/org/account modules/org/scp-catalog modules/org/scp modules/iam/github-oidc modules/state/backend modules/baseline modules/network/vpc modules/network/workload-sg modules/network/tgw modules/audit/log-archive modules/audit/org-trail modules/audit/regional-detection modules/access/identity-center modules/github/repo-settings modules/monitoring/security-alerts modules/monitoring/central-bus modules/finops/cost-controls modules/storage/s3-bucket modules/messaging/sqs-queue modules/eks/cluster modules/iam/service-role modules/database/rds-postgres
STACKS  := live/_org live/shared/tooling/state live/shared/tooling/ci-roles live/shared/log-archive/archive live/shared/security/audit live/prod/prod-core/network live/non-prod/staging/network live/non-prod/test/network live/non-prod/sandbox/network live/shared/network/tgw live/shared/access/identity-center live/shared/github live/shared/security/alerts live/_org/alerts live/non-prod/sandbox/alerts
# Team stacks (live/<env>/<account>/<team>/<stack>) are deliberately NOT in STACKS: they call catalog modules by git tag,
# the tags only exist once the release workflow has run, and CI has no network path to GitHub for them, so `terraform init` would fail here.
# They are covered by scripts/check_team_stacks.py (part of scripts-test), by local/run-teams.sh (Moto, source tags rewritten to local paths)
# and by local/run-tags.sh (Moto, tags resolved from a scratch git repository over file://, which proves the mechanism but not https to GitHub).
# Modules with provider aliases cannot be validated standalone; they are validated via their stack and `terraform test`.
# Stack-level mocked tests (live/**/tests): run by `make unit` together with the module suites.
STACK_TESTS := live/_org/alerts live/non-prod/sandbox/alerts live/shared/access/identity-center live/shared/github live/shared/security/alerts
STANDALONE_MODULES := $(filter-out modules/state/backend modules/audit/log-archive,$(MODULES))

.PHONY: kind-up kind-down kind-demo kind-access kind-demo-flow gitops-kustomize gitops-check gitops-scripts gitops-helm gitops-kubeconform gitops-kyverno docs docs-checkintegration-tags integration-eks integration-baseline check check-fast fmt-check validate lint security unit integration workflows scripts-test scp-lint clean-tf
# Fast inner loop (no provider loads): run while editing. `check` is the full gate (same as CI).
check-fast: fmt-check lint docs-check scripts-test workflows gitops-check
check: fmt-check validate lint docs-check security unit scripts-test scp-lint workflows gitops-check

# Parallelism for validate/unit. Each job loads an ~450 MB provider process, so keep this modest.
JOBS ?= 3

# Module READMEs: the tables between the BEGIN/END_TF_DOCS markers are generated from variables.tf/outputs.tf.
MODULE_DIRS = $$(find modules -name main.tf -not -path '*/.terraform/*' -exec dirname {} \; | sort)
docs:
	@for d in $(MODULE_DIRS); do $(TFDOCS) --config .terraform-docs.yml $$d >/dev/null || exit 1; done; echo "docs regenerated"
docs-check:
	@for d in $(MODULE_DIRS); do \
	  [ -f $$d/README.md ] || { echo "MISSING README.md in $$d (copy another module's and run make docs)"; exit 1; }; \
	  $(TFDOCS) --config .terraform-docs.yml --output-check $$d >/dev/null 2>&1 || { echo "OUT OF DATE: $$d/README.md (run make docs)"; exit 1; }; \
	done; echo "docs ok"

fmt-check:
	terraform fmt -check -recursive

validate:
	@printf '%s\n' $(STACKS) $(STANDALONE_MODULES) | xargs -P $(JOBS) -n1 scripts/tf-one.sh validate

lint:
	$(TFLINT) --recursive --config $(CURDIR)/.tflint.hcl

security:
	$(CHECKOV) -d . --framework terraform --quiet --compact --skip-path .tools

unit:
	@printf '%s\n' $(MODULES) $(STACK_TESTS) | xargs -P $(JOBS) -n1 scripts/tf-one.sh test

# Remove regenerated .terraform dirs (stray full provider copies waste GBs); next init relinks from the cache.
clean-tf:
	find . -name .terraform -type d -not -path './.tools/*' -prune -exec rm -rf {} +

integration:
	local/run-org.sh

workflows:
	$(ACTIONLINT)
	$(ACTIONLINT) gitops/templates/service/workflow/release.yml
	$(ZIZMOR) --no-progress .github gitops/templates/service/workflow

scripts-test:
	python3 -I scripts/tests/test_detect_stacks.py
	python3 -I scripts/tests/test_plan_summary.py
	python3 -I scripts/tests/test_select_changed.py
	python3 -I scripts/tests/test_scp_sim.py
	python3 -I scripts/tests/test_check_cidrs.py
	python3 -I scripts/tests/test_check_test_mocks.py
	python3 -I scripts/check_test_mocks.py modules && python3 -I scripts/check_test_mocks.py live
	python3 -I scripts/check_cidrs.py
	python3 -I scripts/tests/test_check_lock_platforms.py
	python3 -I scripts/check_lock_platforms.py
	python3 -I scripts/tests/test_check_team_stacks.py
	python3 -I scripts/check_team_stacks.py
	python3 -I scripts/tests/test_release_module.py
	python3 -I scripts/release_module.py changelogs
	python3 -I scripts/tests/test_drift_owners.py
	python3 -I scripts/tests/test_bump_image_tag.py
	python3 -I scripts/tests/test_gitea_setup.py
	python3 -I examples/apps/checkout/test_app.py
	python3 -I examples/apps/shop/test_app.py
	python3 -I scripts/tests/test_adoption_metrics.py
	python3 -I scripts/tests/test_check_org_principals.py
	python3 -I scripts/check_org_principals.py

integration-teams:
	local/run-teams.sh

integration-tags:
	local/run-tags.sh

integration-eks:
	local/run-eks.sh

integration-state:
	local/run-state.sh

# Lint the generated SCPs with parliament; the negative control proves the linter can still fail.
scp-lint:
	terraform -chdir=tests/scp-render init -input=false >/dev/null
	terraform -chdir=tests/scp-render apply -auto-approve -input=false >/dev/null
	terraform -chdir=tests/scp-render output -json policies > tests/scp-render/.rendered.json
	$(PYTHON) -W ignore scripts/lint_scp.py tests/scp-render/.rendered.json
	@if $(PYTHON) -W ignore scripts/lint_scp.py scripts/tests/fixtures/scp-unknown-action.json >/dev/null; then echo "negative control FAILED: linter accepted a policy with an unknown action"; exit 1; else echo "negative control ok (unknown action rejected)"; fi

integration-baseline:
	./local/run-baseline.sh

# The long-lived kind demo (ADR 0018, 0019). OPTIONAL, never in CI. `kind-demo` is the whole harness (creates and deletes its own cluster);
# `kind-up` keeps a cluster for hands-on use (Argo CD, Grafana by port-forward); `kind-down` deletes it.
kind-up:
	local/bootstrap-kind.sh && local/build-apps.sh
kind-demo-flow:
	local/demo-flow.sh
kind-down:
	kind delete cluster --name zeal-demo
kind-demo:
	local/run-demo.sh
# Per-team repository access (ADR 0020): Gitea permissions, deployment from the team's own repo only, Argo CD refusals, offline RBAC. OPTIONAL, never in CI.
kind-access:
	local/run-access.sh

# GitOps layer (ADR 0013): no cluster, no network. Needs helm and kubeconform (on PATH, or HELM= / KUBECONFORM=), the kyverno CLI and PyYAML.
# Schemas are vendored under gitops/schemas, so kubeconform never downloads anything.
# Values files: the seed content of the team repositories (examples/team-repos/<team>/<service>/values.yaml, ADR 0020) and the dormant prod example.
GITOPS_VALUES := $(sort $(wildcard examples/team-repos/*/*/values.yaml gitops/env/*/*/*/values.yaml))
GITOPS_PLATFORM := $(wildcard gitops/bootstrap/platform-*.yaml gitops/platform/tenants/*.yaml gitops/platform/projects/*.yaml gitops/platform/applicationsets/teams/*.yaml gitops/platform/external-secrets/*.yaml gitops/platform/kyverno/policies/*.yaml)
KC_ARGS := -strict -summary -kubernetes-version 1.37.0 -schema-location 'gitops/schemas/k8s/{{.NormalizedKubernetesVersion}}-standalone{{.StrictSuffix}}/{{.ResourceKind}}{{.KindSuffix}}.json' -schema-location 'gitops/schemas/crds/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
gitops-check: gitops-scripts gitops-helm gitops-kubeconform gitops-kustomize gitops-kyverno

# The platform layer and the kind overlay must build, validate against the vendored schemas, and the overlay's local values must not leak into the real layer.
KUBECTL ?= kubectl
gitops-kustomize:
	@for d in gitops/bootstrap gitops/platform local/kind/bootstrap local/kind/platform; do $(KUBECTL) kustomize $$d | $(KUBECONFORM) $(KC_ARGS) - || { echo "kustomize/kubeconform failed for $$d"; exit 1; }; done
	@for d in gitops/bootstrap gitops/platform; do if $(KUBECTL) kustomize $$d | grep -qE 'kind\.local|gitea'; then echo "kind-only values leaked into $$d"; exit 1; fi; done; echo "kind overlay stays out of the real layer"
	@if $(KUBECTL) kustomize gitops/platform | grep -qE 'prod-eks|name: prod$$'; then echo "a prod example is applied by gitops/platform"; exit 1; else echo "dormant prod example is not applied"; fi

gitops-scripts:
	$(PYTHON) scripts/tests/test_argocd_rbac_policy.py
	HELM=$(HELM) $(PYTHON) scripts/tests/test_check_gitops.py
	HELM=$(HELM) $(PYTHON) scripts/check_gitops.py

# helm lint with each example's values (the chart refuses empty required values by schema), plus a negative control.
gitops-helm:
	@for v in $(GITOPS_VALUES); do $(HELM) lint gitops/templates/service -f $$v >/dev/null || { echo "helm lint failed for $$v"; exit 1; }; $(HELM) template x gitops/templates/service -f $$v >/dev/null || exit 1; done; echo "helm lint/template ok ($(words $(GITOPS_VALUES)) example(s))"
	@if $(HELM) lint gitops/templates/service --set team=payments --set service=x --set environment=sandbox --set image.repository=r --set image.tag=latest >/dev/null 2>&1; then echo "negative control FAILED: chart accepted image.tag=latest"; exit 1; else echo "negative control ok (latest tag rejected by the values schema)"; fi

# Rendered examples go to kubeconform on stdin (no temp files); the platform manifests are validated in place; invalid fixtures must be rejected.
gitops-kubeconform:
	@for v in $(GITOPS_VALUES); do ns=$$(echo $$v | awk -F/ '{print $$(NF-2)}'); app=$$(echo $$v | awk -F/ '{print $$(NF-1)}'); $(HELM) template $$app gitops/templates/service -n $$ns -f $$v | $(KUBECONFORM) $(KC_ARGS) - || exit 1; done
	@for v in $(GITOPS_VALUES); do ns=$$(echo $$v | awk -F/ '{print $$(NF-2)}'); app=$$(echo $$v | awk -F/ '{print $$(NF-1)}'); k=local/kind/values/$$ns/$$app.yaml; if [ -f $$k ]; then $(HELM) template $$app gitops/templates/service -n $$ns -f $$v -f $$k | $(KUBECONFORM) $(KC_ARGS) - || exit 1; fi; done; echo 'kind values render and validate (ServiceMonitor included)'
	$(KUBECONFORM) $(KC_ARGS) $(GITOPS_PLATFORM)
	@for f in scripts/tests/fixtures/gitops/bad-*.yaml; do if $(KUBECONFORM) $(KC_ARGS) $$f >/dev/null 2>&1; then echo "negative control FAILED: kubeconform accepted $$f"; exit 1; fi; done; echo "negative controls ok (invalid fixtures rejected)"

# kyverno test, then a negative control: with every expectation flipped the run must FAIL (a policy that matches nothing would still pass).
gitops-kyverno:
	$(KYVERNO) test --fail-only gitops/platform/kyverno/tests
	python3 -I scripts/kyverno_negative_control.py $(KYVERNO) gitops/platform/kyverno/policies gitops/platform/kyverno/tests
	@for v in $(GITOPS_VALUES); do ns=$$(echo $$v | awk -F/ '{print $$(NF-2)}'); app=$$(echo $$v | awk -F/ '{print $$(NF-1)}'); $(HELM) template $$app gitops/templates/service -n $$ns -f $$v | $(KYVERNO) apply gitops/platform/kyverno/policies -r /dev/stdin | tail -1 | grep -q 'fail: 0, warn: 0, error: 0' || { echo "the chart output for $$v violates a baseline policy"; exit 1; }; done; echo "chart output satisfies the baseline policies (kyverno apply)"
	@if $(KYVERNO) apply gitops/platform/kyverno/policies -r gitops/platform/kyverno/tests/workloads.yaml >/dev/null 2>&1; then echo "negative control FAILED: kyverno apply accepted the bad workloads"; exit 1; else echo "negative control ok (bad workloads rejected by kyverno apply)"; fi
