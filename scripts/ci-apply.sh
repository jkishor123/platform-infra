#!/usr/bin/env bash
# ci-apply.sh <stack-dir> <approved-summary-file>
# Re-plans, then applies ONLY if the values-free summary equals the one a human approved. Any drift between approval
# and apply (main moved, infra changed) aborts, and the run must be re-approved.
set -euo pipefail
STACK="${1:?stack dir}"; APPROVED="$(cd "$(dirname "${2:?approved summary}")" && pwd)/$(basename "$2")"
cd "$STACK"
SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
terraform init -input=false >/dev/null
terraform plan -input=false -lock-timeout=300s -out=tfplan >plan.log 2>&1 || { tail -n 40 plan.log; exit 1; }
terraform show -json tfplan > plan.json
python3 -I "$SCRIPTS/plan_summary.py" plan.json > now.summary
rm -f plan.json
if ! diff -u "$APPROVED" now.summary; then
  echo "ABORT: plan changed since approval. Re-run the workflow to approve the new plan." >&2
  rm -f tfplan; exit 3
fi
[ "$(cat now.summary)" = "no changes" ] && { echo "nothing to apply"; rm -f tfplan; exit 0; }
terraform apply -input=false -lock-timeout=300s tfplan
rm -f tfplan
