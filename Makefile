# Phase 1 quality gates. Same commands will run in GitHub Actions (Phase 2).
SHELL := /bin/bash
TFLINT     ?= $(CURDIR)/.tools/bin/tflint
CHECKOV    ?= $(CURDIR)/.tools/venv/bin/checkov
ACTIONLINT ?= $(CURDIR)/.tools/bin/actionlint
ZIZMOR     ?= $(CURDIR)/.tools/venv/bin/zizmor
TFDOCS     ?= $(CURDIR)/.tools/bin/terraform-docs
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

MODULES := modules/org/ou modules/org/account modules/org/scp-catalog modules/org/scp modules/iam/github-oidc modules/state/backend modules/baseline modules/network/vpc modules/network/tgw modules/audit/log-archive modules/audit/org-trail modules/audit/regional-detection modules/access/identity-center modules/github/repo-settings modules/monitoring/security-alerts modules/monitoring/central-bus modules/finops/cost-controls
STACKS  := live/_org live/shared/tooling/state live/shared/tooling/ci-roles live/shared/log-archive/archive live/shared/security/audit live/prod/prod-core/network live/non-prod/staging/network live/non-prod/test/network live/non-prod/sandbox/network live/shared/network/tgw live/shared/access/identity-center live/shared/github live/shared/security/alerts live/_org/alerts
# Modules with provider aliases cannot be validated standalone; they are validated via their stack and `terraform test`.
STANDALONE_MODULES := $(filter-out modules/state/backend modules/audit/log-archive,$(MODULES))

.PHONY: docs docs-check integration-baseline check check-fast fmt-check validate lint security unit integration workflows scripts-test scp-lint clean-tf
# Fast inner loop (no provider loads): run while editing. `check` is the full gate (same as CI).
check-fast: fmt-check lint docs-check scripts-test workflows
check: fmt-check validate lint docs-check security unit scripts-test scp-lint workflows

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
	@printf '%s\n' $(MODULES) | xargs -P $(JOBS) -n1 scripts/tf-one.sh test

# Remove regenerated .terraform dirs (stray full provider copies waste GBs); next init relinks from the cache.
clean-tf:
	find . -name .terraform -type d -not -path './.tools/*' -prune -exec rm -rf {} +

integration:
	local/run-org.sh

workflows:
	$(ACTIONLINT)
	$(ZIZMOR) --no-progress .github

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
